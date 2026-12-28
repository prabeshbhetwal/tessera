import AppKit
import os
import TesseraCore

enum VerifySplitReopen {
    private enum Failure: Error {
        case loneSurvivorShrank, loneSurvivorStillWatched, trayReopenNotTiled, normalSwitchMoved
    }

    @MainActor static func run() async throws {
        try await verifyLoneSurvivorExpandsAndStopsWatching()
        try await verifyTrayReopenTilesOrderedOutWindow()
        try await verifyNormalActivationDoesNotRetile()
    }

    /// Closing a 2-window full-width row down to a lone survivor expands it to the full display
    /// (ignoring stale multi-app resize widths and gapped 1-app splits) and stops watching it alone.
    @MainActor private static func verifyLoneSurvivorExpandsAndStopsWatching() async throws {
        let usable = CGRect(x: 0, y: 0, width: 3840, height: 1050)
        let fixture = ClosePriorityFixture([
            ("com.t3tools.t3code", CGRect(x: 0, y: 0, width: 1920, height: 1050)),
            ("com.electron.wispr-flow", CGRect(x: 1920, y: 0, width: 1920, height: 1050)),
        ], frontToBack: [1, 0], usable: usable)
        let (watchers, model, display) = makeWatchers(fixture: fixture, usable: usable)
        defer { watchers.stop() }
        let key = display.id.storageKey

        // Seed the exact PraBookPro history: two multi-app resizes 7 pt apart (1161 & 1168) plus a gapped solo split.
        var threeApp = makeSplit(["com.t3tools.t3code", "fixture.hopper", "fixture.antigravity"],
                                 widths: [1161, 1739, 940], updated: 1, display: key, usable: usable)
        threeApp.recordResize(threeApp.slots[0], usable: usable)
        var twoApp = makeSplit(["com.t3tools.t3code", "fixture.antigravity"],
                               widths: [1168, 2672], updated: 2, display: key, usable: usable)
        twoApp.recordResize(twoApp.slots[0], usable: usable)
        var gappedSolo = LearnedSplit(
            key: SplitKey(display: key, bundleIDs: ["com.t3tools.t3code"]),
            slots: [Slot(bundleID: "com.t3tools.t3code", rect: UnitRect(CGRect(x: 424, y: 0, width: 2550, height: 1050), in: usable))],
            updated: Date(timeIntervalSinceReferenceDate: 3))
        gappedSolo.recordResize(gappedSolo.slots[0], usable: usable)
        model.settings.learnedSplits = [threeApp, twoApp, gappedSolo]

        watchers.watch(fixture.visible(), display: display)
        fixture.remove(1)
        watchers.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[1].element)

        try await wait(for: .loneSurvivorShrank) {
            guard watchers.pendingFills[key] == nil,
                  let live = fixture.visible().first(where: { $0.window == fixture.windows[0] }) else { return false }
            return WindowService.matches(live.frame, usable)
        }
        guard watchers.watchers[key]?.watched.isEmpty != false else { throw Failure.loneSurvivorStillWatched }
        print("PASS: Closing to a lone survivor fills the display (ignoring stale multi-app/gapped widths) and stops solo watching")
    }

    /// Re-showing an ordered-out tray app window (reused CGWindowID already in `WindowLifecycleMonitor`) tiles it
    /// with the lone window on screen even when the app orders the window front before activating and fires a racing focus event.
    @MainActor private static func verifyTrayReopenTilesOrderedOutWindow() async throws {
        let usable = CGRect(x: 0, y: 0, width: 3840, height: 1050)
        let t3Before = CGRect(x: 0, y: 0, width: 1168, height: 1050)
        let unisyncBefore = CGRect(x: 1280, y: 0, width: 1280, height: 1050)
        let fixture = ClosePriorityFixture([
            ("com.t3tools.t3code", t3Before),
            ("org.unisync.desktop", unisyncBefore),
        ], frontToBack: [0], usable: usable)
        let t3 = fixture.windows[0], unisync = fixture.windows[1]

        @MainActor final class ProbeState {
            var onScreen: [pid_t: Set<CGWindowID>]
            var frontPID: pid_t
            init(onScreen: [pid_t: Set<CGWindowID>], frontPID: pid_t) {
                self.onScreen = onScreen
                self.frontPID = frontPID
            }
        }
        let probeState = ProbeState(onScreen: [t3.pid: [t3.windowID!]], frontPID: t3.pid)
        let probe = SplitWatchers.ProcessProbe(
            onScreenWindows: { probeState.onScreen },
            hiddenPIDs: { [] },
            appInfo: { pid in
                if pid == t3.pid { return (t3.bundleID, false, probeState.frontPID == t3.pid) }
                if pid == unisync.pid { return (unisync.bundleID, false, probeState.frontPID == unisync.pid) }
                return nil
            }
        )
        // UniSync's ordered-out window ID is already known from `.optionAll`.
        let lifecycle = WindowLifecycleMonitor(existingWindows: [unisync.pid: [unisync.windowID!]])
        let (watchers, model, display) = makeWatchers(fixture: fixture, usable: usable, lifecycle: lifecycle, probe: probe)
        defer { watchers.stop() }
        let key = display.id.storageKey
        model.settings.learnedSplits = [makeSplit(["com.t3tools.t3code", "org.unisync.desktop"],
                                                  widths: [1920, 1920], updated: 10, display: key, usable: usable)]
        watchers.recordOnScreenPresence()

        // UniSync shows its reused window BEFORE activating.
        fixture.state.withLock { $0.frontToBack = [unisync, t3] }
        probeState.onScreen[unisync.pid] = [unisync.windowID!]
        probeState.frontPID = unisync.pid

        watchers.joinSoon(pid: unisync.pid, launched: false, activated: true)
        let reopenToken = watchers.pendingJoinIDs[unisync.pid]
        lifecycle.created(unisync.pid, windowID: 980_001, origin: watchers.windows.mutationContext.capture())
        guard reopenToken != nil, watchers.pendingJoinIDs[unisync.pid] == reopenToken else {
            throw Failure.trayReopenNotTiled
        }
        // Simulate an immediate AX focus-changed notification racing the async `hasMinimisedWindow` check.
        watchers.joinSoon(pid: unisync.pid, launched: false, focusChanged: true)

        try await wait(for: .trayReopenNotTiled, attempts: 120) {
            let live = fixture.visible()
            guard let t3Frame = live.first(where: { $0.window == t3 })?.frame,
                  let uniFrame = live.first(where: { $0.window == unisync })?.frame else { return false }
            return WindowService.matches(t3Frame, CGRect(x: 0, y: 0, width: 1920, height: 1050))
                && WindowService.matches(uniFrame, CGRect(x: 1920, y: 0, width: 1920, height: 1050))
        }
        print("PASS: A tray reopen keeps its reused window ID and survives racing AX creation and focus notifications")

        // Supersede the probe before it returns. Its buffered AX ID cannot survive without a join origin.
        watchers.stop()
        fixture.state.withLock { $0.frontToBack = [t3] }
        probeState.onScreen[unisync.pid] = []
        probeState.frontPID = t3.pid
        watchers.recordOnScreenPresence()
        fixture.state.withLock { $0.frontToBack = [unisync, t3] }
        probeState.onScreen[unisync.pid] = [unisync.windowID!]
        probeState.frontPID = unisync.pid
        watchers.pendingNewWindows[unisync.pid] = [980_000]
        watchers.joinSoon(pid: unisync.pid, launched: false, activated: true)
        lifecycle.created(unisync.pid, windowID: 980_002, origin: watchers.windows.mutationContext.capture())
        guard watchers.pendingNewWindows[unisync.pid] == nil,
              watchers.pendingReopenChecks[unisync.pid]?.announced == [980_002],
              watchers.supersededNewWindows[unisync.pid]?[980_000] == [key] else { throw Failure.trayReopenNotTiled }
        watchers.windows.mutationContext.supersedeLayouts(on: [key])
        try await wait(for: .trayReopenNotTiled) { watchers.pendingReopenChecks[unisync.pid] == nil }
        guard watchers.pendingNewWindows[unisync.pid] == nil, watchers.lookOrigins[unisync.pid] == nil,
              watchers.supersededNewWindows[unisync.pid] == nil else {
            throw Failure.trayReopenNotTiled
        }
        print("PASS: A superseded tray reopen discards buffered window IDs before the next join")
    }

    /// Activating an app whose window was already visible on screen does not unexpectedly auto-tile untiled windows.
    @MainActor private static func verifyNormalActivationDoesNotRetile() async throws {
        let usable = CGRect(x: 0, y: 0, width: 3840, height: 1050)
        let t3Before = CGRect(x: 0, y: 0, width: 1168, height: 1050)
        let unisyncBefore = CGRect(x: 1280, y: 0, width: 1280, height: 1050)
        let fixture = ClosePriorityFixture([
            ("com.t3tools.t3code", t3Before),
            ("org.unisync.desktop", unisyncBefore),
        ], frontToBack: [1, 0], usable: usable)
        let t3 = fixture.windows[0], unisync = fixture.windows[1]

        let onScreen: [pid_t: Set<CGWindowID>] = [t3.pid: [t3.windowID!], unisync.pid: [unisync.windowID!]]
        let probe = SplitWatchers.ProcessProbe(
            onScreenWindows: { onScreen },
            hiddenPIDs: { [] },
            appInfo: { pid in
                if pid == t3.pid { return (t3.bundleID, false, false) }
                if pid == unisync.pid { return (unisync.bundleID, false, true) }
                return nil
            }
        )
        let lifecycle = WindowLifecycleMonitor(existingWindows: [unisync.pid: [unisync.windowID!]])
        let (watchers, model, display) = makeWatchers(fixture: fixture, usable: usable, lifecycle: lifecycle, probe: probe)
        defer { watchers.stop() }
        model.settings.learnedSplits = [makeSplit(["com.t3tools.t3code", "org.unisync.desktop"],
                                                  widths: [1920, 1920], updated: 10, display: display.id.storageKey, usable: usable)]
        watchers.recordOnScreenPresence()

        watchers.joinSoon(pid: unisync.pid, launched: false, activated: true)
        try await Task.sleep(for: .milliseconds(700))
        guard fixture.state.withLock({ $0.writes.isEmpty }) else { throw Failure.normalSwitchMoved }
        print("PASS: Activating an already-visible app leaves untiled windows undisturbed")
    }

    @MainActor static func makeWatchers(
        fixture: ClosePriorityFixture, usable: CGRect,
        lifecycle: WindowLifecycleMonitor = WindowLifecycleMonitor(),
        probe: SplitWatchers.ProcessProbe = .live, write: ExecutorFixture.Write? = nil,
        unread: @escaping @Sendable () -> [CGRect] = { [] }, space: @escaping @Sendable () -> UInt64 = { 1 }
    ) -> (SplitWatchers, SettingsModel, DisplayContext) {
        let model = SettingsModel()
        model.settings.snapSeconds = 0
        let display = DisplayContext(
            id: DisplayID(vendor: 19501, model: 3678, serial: 1129796938, uuid: nil), visibleFrame: usable,
            range: ColumnRange(minCols: 3, maxCols: 6, defaultCols: 5, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 6, gap: 0, padding: 0))
        let key = display.id.storageKey
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [.init(number: 1, key: key, bounds: display.frame)])
        }, workspaces: { [key: space()] })
        let service = WindowService(readFrame: fixture.read, writeFrame: write ?? fixture.write,
                                    visibleWindows: { _, _, _, retaining in fixture.visible(retaining: retaining) },
                                    removalKind: fixture.removal, unreadWindows: unread, mutationContext: context)
        let displays = DisplayService(settings: { model.settings }, displays: [display])
        return (SplitWatchers(windows: service, displays: displays, model: model, lifecycle: lifecycle, probe: probe),
                model, display)
    }

    private static func makeSplit(_ apps: [String], widths: [CGFloat], updated: Double, display: String, usable: CGRect) -> LearnedSplit {
        var x: CGFloat = 0
        let slots = zip(apps, widths).map { app, width in
            defer { x += width }
            return Slot(bundleID: app, rect: UnitRect(CGRect(x: x, y: 0, width: width, height: usable.height), in: usable))
        }
        return LearnedSplit(key: SplitKey(display: display, bundleIDs: apps), slots: slots,
                            updated: Date(timeIntervalSinceReferenceDate: updated))
    }

    @MainActor private static func wait(for failure: Failure, attempts: Int = 80, until condition: () throws -> Bool) async throws {
        for _ in 0..<attempts {
            if try condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw failure
    }
}
