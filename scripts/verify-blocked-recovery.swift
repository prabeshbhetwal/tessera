import AppKit
import os
import TesseraCore

/// A close whose space can't be filled lets go: the windows left are watched where they stand and nothing fires late.
@MainActor
enum VerifyBlockedRecovery {
    static func run() async throws {
        let checks = CheckList()
        await dropsAfterAMove(checks)
        await dropsOutOfRetries(checks)
        await dropsForAnExcludedApp(checks)
        await dropsForAWindowOnAnotherDisplay(checks)
        await waitsForUnreadWindows(checks)
        await keepsAHandMoveBeforeTheFirstLook(checks)
        await keepsAHandMoveOfAWindowUnreadAtTheClose(checks)
        await waitsForUnreadWindowsWhereAWindowWouldGo(checks)
        await waitsForAHiddenGroupToReturn(checks)
        try checks.finish()
    }

    /// Three windows side by side; the middle one (index 1) is the one that goes.
    private struct Setup {
        let fixture: ClosePriorityFixture
        let model: SettingsModel
        let unread = OSAllocatedUnfairLock(initialState: [CGRect]())
        /// Windows whose app doesn't answer when asked for a frame.
        let silent = OSAllocatedUnfairLock(initialState: [WindowRef]())
        let watchers: SplitWatchers
        let display: DisplayContext

        @MainActor init(lastWidth: CGFloat = 1200) {
            fixture = ClosePriorityFixture([
                ("browser", VerifyClosePriority.rect(0, 1200)), ("closing", VerifyClosePriority.rect(1200, 1440)),
                ("workbench", VerifyClosePriority.rect(2640, lastWidth))
            ], frontToBack: [2, 1, 0])
            let model = SettingsModel()
            model.settings.snapSeconds = 0
            self.model = model
            let display = DisplayContext(
                id: DisplayID(vendor: 71, model: 72, serial: 73, uuid: nil), visibleFrame: ClosePriorityFixture.usable,
                range: ColumnRange(minCols: 2, maxCols: 6, defaultCols: 5, maxRows: 2, isPortrait: false),
                profile: DisplayProfile(columns: 5, gap: 0, padding: 0))
            let key = display.id.storageKey
            let context = WindowMutationContext(topology: {
                WindowTopology(primary: 1, displays: [.init(number: 1, key: key, bounds: display.frame)])
            }, workspaces: { [key: 1] })
            let service = WindowService(
                readFrame: { [fixture, silent] window in silent.withLock { $0.contains(window) } ? nil : fixture.read(window) },
                writeFrame: fixture.write,
                visibleWindows: { [fixture] _, _, excluding, retaining in
                    fixture.visible(retaining: retaining).filter { !excluding.contains($0.window.bundleID ?? "") }
                }, removalKind: fixture.removal, unreadWindows: { [unread] in unread.withLock { $0 } }, mutationContext: context)
            watchers = SplitWatchers(windows: service, displays: DisplayService(settings: { model.settings }, displays: [display]),
                                     model: model)
            self.display = display
            watchers.watch(fixture.visible(), display: display)
        }

        var key: String { display.id.storageKey }
        @MainActor var record: SplitWorkspaceStore.Record? { watchers.workspaceStore[watchers.workspaceKey(key)] }
        var untouched: Bool { fixture.state.withLock { $0.writes.isEmpty } }

        /// The window leaves the window list while its app says nothing about it: the recovery keeps looking.
        @MainActor func vanish() {
            let before = fixture.visible()
            let gone = fixture.windows[1]
            fixture.state.withLock { state in state.frontToBack.removeAll { $0 == gone } }
            watchers.watchers[key]?.stop()
            watchers.fillSoon(before, displayKey: key)
        }

        /// The app says its window closed.
        @MainActor func close() {
            fixture.remove(1)
            watchers.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[1].element)
        }

        @MainActor func watchesOnly(_ indices: [Int]) -> Bool {
            let live = fixture.visible().filter { entry in indices.contains { fixture.windows[$0] == entry.window } }
            return live.count == indices.count && watchers.watchers[key]?.watches(live) == true
                && record?.recoveryPending == false && record?.group.count == indices.count
        }
    }

    private static func came(_ condition: () async -> Bool) async -> Bool {
        await eventually(condition)
        return await condition()
    }

    private static func dropsAfterAMove(_ checks: CheckList) async {
        let setup = Setup()
        defer { setup.watchers.stop() }
        setup.vanish()
        await eventually { setup.record?.survivors != nil }
        let (moved, gone) = (setup.fixture.windows[0], setup.fixture.windows[1])
        setup.fixture.state.withLock { state in
            state.frames[moved.windowID!]?.size.width = 900
            state.removed[gone.windowID!] = false
        }
        let done = await came { setup.watchers.pendingFills[setup.key] == nil }
        checks.expect(done && setup.untouched && setup.watchesOnly([0, 2]),
                      "A window moved since the close is left alone, and the windows left are watched")
    }

    private static func dropsOutOfRetries(_ checks: CheckList) async {
        let setup = Setup()
        defer { setup.watchers.stop() }
        setup.vanish()
        // A new watch ignores everything until it has settled.
        try? await Task.sleep(for: SplitWatcher.settle + .milliseconds(100))
        setup.watchers.cancelPendingWork()
        for retry in 1...SplitWatchers.recoveryRetryLimit {
            await setup.watchers.readAndArm(setup.display)
            checks.expect(setup.watchers.pendingResumes[setup.key] != nil && setup.record?.recoveryRetries == retry,
                          "Retry \(retry) of an unconfirmed close still runs")
            setup.watchers.cancelPendingWork()
        }
        await setup.watchers.readAndArm(setup.display)
        checks.expect(setup.watchers.pendingResumes[setup.key] == nil && setup.untouched && setup.watchesOnly([0, 2]),
                      "Out of retries, the recovery ends and the windows left are watched")
    }

    private static func dropsForAnExcludedApp(_ checks: CheckList) async {
        let setup = Setup()
        defer { setup.watchers.stop() }
        setup.model.settings.autoTileExcludedBundleIDs = ["closing"]
        setup.watchers.fillSoon(setup.fixture.visible(), displayKey: setup.key)
        let done = await came { setup.watchers.pendingFills[setup.key] == nil }
        checks.expect(done && setup.untouched && setup.watchesOnly([0, 2]),
                      "Excluding a member's app ends the recovery and watches the others")
    }

    private static func dropsForAWindowOnAnotherDisplay(_ checks: CheckList) async {
        let setup = Setup()
        defer { setup.watchers.stop() }
        let gone = setup.fixture.windows[1]
        setup.vanish()
        setup.fixture.state.withLock { $0.frames[gone.windowID!]?.origin.x = 5000 }
        let done = await came { setup.watchers.pendingFills[setup.key] == nil }
        checks.expect(done && setup.untouched && setup.watchesOnly([0, 2]),
                      "A member found on another display ends the recovery and the others are watched")
    }

    private static func waitsForUnreadWindows(_ checks: CheckList) async {
        for known in [false, true] {
            let setup = Setup()
            defer { setup.watchers.stop() }
            let silent = CGRect(x: 1400, y: 100, width: 900, height: 700)
            setup.unread.withLock { $0 = [silent] }
            if known {
                setup.watchers.workspaceStore[setup.watchers.workspaceKey(setup.key)]?.backgroundWindows = [
                    999: .init(pid: 999, frame: silent, coveringMembers: [])
                ]
            }
            setup.close()
            if known {
                let filled = await came { !setup.untouched }
                checks.expect(filled, "A silent window already known to lie behind the group doesn't hold up the fill")
                continue
            }
            await eventually { setup.record?.survivors != nil }
            try? await Task.sleep(for: SplitWatcher.settle + .milliseconds(200))
            checks.expect(setup.untouched && setup.record?.recoveryPending == true,
                          "A window that doesn't answer where the group stands holds the fill")
            setup.unread.withLock { $0 = [] }
            let filled = await came { !setup.untouched }
            checks.expect(filled, "The space is filled once that window answers")
        }
    }
    /// The move comes after the close and before the recovery reads the windows for the first time.
    private static func keepsAHandMoveBeforeTheFirstLook(_ checks: CheckList) async {
        for quits in [false, true] {
            let setup = Setup()
            defer { setup.watchers.stop() }
            if quits {
                setup.watchers.watchers[setup.key]?.stop()
                setup.fixture.remove(1)
                setup.watchers.applicationTerminated(setup.fixture.windows[1].pid)
            } else {
                setup.close()
            }
            await eventually { setup.record?.survivors != nil }  // where the windows stood at the close is noted
            setup.fixture.state.withLock { [moved = setup.fixture.windows[0]] in $0.frames[moved.windowID!]?.size.width = 900 }
            let done = await came { setup.watchesOnly([0, 2]) || !setup.untouched }
            checks.expect(done && setup.untouched,
                          "A window moved right after \(quits ? "an app quits" : "a window closes") stays where it was put")
        }
    }

    /// One of the windows left doesn't answer at the close, and the first look that can read it comes after the move.
    private static func keepsAHandMoveOfAWindowUnreadAtTheClose(_ checks: CheckList) async {
        for moves in [true, false] {
            let setup = Setup()
            defer { setup.watchers.stop() }
            let survivor = setup.fixture.windows[0]
            setup.silent.withLock { $0 = [survivor] }
            setup.close()
            await eventually { setup.record?.survivors != nil }  // where the windows stood at the close is noted
            if moves { setup.fixture.state.withLock { $0.frames[survivor.windowID!]?.size.width = 900 } }
            setup.silent.withLock { $0 = [] }
            let done = await came { setup.watchesOnly([0, 2]) || !setup.untouched }
            checks.expect(done && setup.untouched == moves, moves
                              ? "A window moved while its app didn't answer at a close stays where it was put"
                              : "The space is still filled when a window that didn't answer at a close hasn't moved")
        }
    }

    /// The remembered split for the two windows left reaches a strip none of the three covered, where an app is silent.
    private static func waitsForUnreadWindowsWhereAWindowWouldGo(_ checks: CheckList) async {
        let setup = Setup(lastWidth: 900)
        defer { setup.watchers.stop() }
        let usable = ClosePriorityFixture.usable
        setup.model.settings.learnedSplits = [LearnedSplit(
            key: SplitKey(display: setup.key, bundleIDs: ["browser", "workbench"]),
            slots: [Slot(bundleID: "browser", rect: UnitRect(VerifyClosePriority.rect(0, 1840), in: usable)),
                    Slot(bundleID: "workbench", rect: UnitRect(VerifyClosePriority.rect(1840, 2000), in: usable))], updated: .now)]
        setup.unread.withLock { $0 = [CGRect(x: 3600, y: 100, width: 200, height: 700)] }
        setup.close()
        try? await Task.sleep(for: SplitWatcher.settle * 2 + .milliseconds(400))
        checks.expect(setup.untouched && setup.record?.recoveryPending == true,
                      "A window that doesn't answer where a tile would go holds the fill")
        setup.unread.withLock { $0 = [] }
        let filled = await came { !setup.untouched }
        checks.expect(filled, "The tiles take their places once that window answers")
    }

    private static func waitsForAHiddenGroupToReturn(_ checks: CheckList) async {
        let setup = Setup()
        defer { setup.watchers.stop() }
        let members = setup.fixture.visible(), origin = setup.watchers.workspaceKey(setup.key)
        setup.fixture.state.withLock { $0.frontToBack = [] }
        setup.watchers.watchers[setup.key]?.stop()
        setup.watchers.workspaceStore.remember([], at: origin, topology: setup.record!.topology, baselineAt: .now)
        setup.watchers.workspaceStore.reserve(members, at: origin)
        setup.watchers.workspaceStore[origin]?.recoveryPending = true
        setup.watchers.workspaceStore[origin]?.recoveryRetries = SplitWatchers.recoveryRetryLimit
        await setup.watchers.readAndArm(setup.display)
        checks.expect(setup.watchers.pendingResumes[setup.key] == nil, "Out of retries, a hidden group isn't looked for at every focus change")
        setup.fixture.state.withLock { $0.frontToBack = [members[0].window] }
        await setup.watchers.readAndArm(setup.display)
        checks.expect(setup.watchers.pendingResumes[setup.key] != nil, "It is looked for again once one of its windows is back")
    }
}
