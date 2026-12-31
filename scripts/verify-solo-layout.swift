import AppKit
import TesseraCore

/// Drives the production AX callbacks, debounce, fill and join against synthetic window frames only.
@MainActor enum VerifySoloLayout {
    enum Failure: Error { case wrongFrame, missedLearning, unexpectedLearning, undo, staleMove, splitChanged, commandFailed }
    nonisolated static let screen = CGRect(x: 0, y: 0, width: 3840, height: 1050)
    nonisolated static let half = CGRect(x: 0, y: 0, width: 1920, height: 1050)
    nonisolated static let third = CGRect(x: 1280, y: 0, width: 1280, height: 1050)
    nonisolated static let custom = CGRect(x: 1320, y: 40, width: 1200, height: 930)
    nonisolated static let remembered = CGRect(x: 802, y: 0, width: 1758, height: 1050)
    nonisolated static let app = "fixture.editor"

    static func pair() -> ClosePriorityFixture {
        ClosePriorityFixture([(app, half), ("fixture.peer", half.offsetBy(dx: 1920, dy: 0))],
                             frontToBack: [0, 1], usable: screen)
    }

    static func run() async throws {
        try await learnAndRestore()
        try await close(mode: .third, saved: nil, minimise: false, expected: third)
        try await close(mode: .keep, saved: nil, minimise: false, expected: half)
        try await close(mode: .third, saved: custom, minimise: true, expected: custom)
        try await close(mode: .third, saved: custom, minimise: true, expected: half, leaveSpace: true)
        try await constrainedWindow()
        try await staleAndUnattended()
        try await rememberSplitUnifiesSoloAndCloseRecovery()
        try await tileAndForgetRespectSoloPreferences()
        try await rememberAndForgetRejectCoveredOrUnreadWindows()
        try await tileEvenlySuppressesSoloLearningUntilUndone()
        try await keepInPlacePreservesWorkspaceReservations()
        try await startupRestoresStackedPairDespiteLegacySoloSplit()
        print("PASS: Solo defaults, saved app priority, keep, minimise reservations, manual learning, Remember Split, Tile, Forget and Undo")
    }

    private final class Mouse { var down = false }

    private static func learnAndRestore() async throws {
        let fixture = pair()
        let (owner, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: screen)
        defer { owner.stop() }
        let mouse = Mouse()
        owner.mouseDown = { mouse.down }
        let key = display.id.storageKey
        var layout = SoloLayout()
        layout.learn = true
        layout.restoreOnOpen = true
        model.settings.setSoloLayout(layout, on: display)
        model.onChange = { [weak owner] next in owner?.configurationChanged(next) }
        owner.configurationChanged(model.settings)
        let first = fixture.windows[0]
        owner.watch(fixture.visible(), display: display)
        fixture.remove(1)
        owner.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[1].element)
        for _ in 0..<100 {
            if owner.pendingFills[key] == nil, owner.soloObservers[key]?.watched == [first] { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        guard fixture.visible().first?.frame == screen, let solo = owner.soloObservers[key],
              owner.watchers[key]?.watched.isEmpty != false,
              model.settings.soloLayouts?[key]?.apps.isEmpty == true else { throw Failure.wrongFrame }
        mouse.down = true
        _ = fixture.write(CoordinateSpace.toAX(custom, primaryHeight: screen.height), first, false)
        solo.handle(kAXResizedNotification, element: first.element)
        solo.handle(kAXMovedNotification, element: first.element)
        mouse.down = false
        for _ in 0..<60 {
            if model.settings.soloLayouts?[key]?.apps[app] != nil { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        guard let saved = model.settings.soloLayouts?[key]?.apps[app],
              WindowService.matches(saved.absolute(in: screen), custom) else { throw Failure.missedLearning }
        guard model.settings.learnedSplits.isEmpty else { throw Failure.splitChanged }
        print("PASS: Closing to one window keeps a separate hand-resize observer without learning the automatic fill")
        // A new process for the same app opens alone. The join must honour the learned frame.
        let next = pair()
        next.remove(1)
        let (newOwner, newModel, newDisplay) = VerifySplitReopen.makeWatchers(fixture: next, usable: screen)
        defer { newOwner.stop() }
        newOwner.mouseDown = { false }
        newModel.settings = model.settings
        let ticket = newOwner.windows.mutationContext.capture()
        let request = SplitWatchers.JoinRequest(pid: next.windows[0].pid, trigger: "launch", origin: ticket,
                                                 known: [:], groups: [:], startsGroups: true, restored: false,
                                                 existing: [], restoringMinimised: false, freshApp: true)
        let outcome = await newOwner.join(request)
        guard outcome.0 == .tiled, let landed = next.visible().first?.frame,
              WindowService.matches(landed, custom), let move = newOwner.lastSoloMove,
              move.display == newDisplay.id.storageKey else { throw Failure.wrongFrame }
        let undo = await newOwner.windows.undoLast(expectedMarker: move.marker)
        guard undo.restored, next.visible().first?.frame == half else { throw Failure.undo }
        print("PASS: Fresh single-window launch restores the saved frame and records a reversible move")
    }

    private static func close(mode: SoloMode, saved: CGRect?, minimise: Bool, expected: CGRect,
                              leaveSpace: Bool = false) async throws {
        let fixture = pair()
        let (owner, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: screen)
        defer { owner.stop() }
        var layout = SoloLayout()
        layout.mode = mode
        if let saved { layout.remember(saved, for: app, usable: screen) }
        model.settings.setSoloLayout(layout, on: display)
        if leaveSpace { model.settings.splitOnMinimise = .leaveSpace }
        owner.watch(fixture.visible(), display: display)
        let key = display.id.storageKey
        fixture.remove(1, minimised: minimise)
        owner.watchers[key]?.handle(minimise ? kAXWindowMiniaturizedNotification : kAXUIElementDestroyedNotification,
                                    element: fixture.windows[1].element)
        for _ in 0..<100 where owner.pendingFills[key] != nil { try await Task.sleep(for: .milliseconds(40)) }
        guard let landed = fixture.visible().first?.frame, WindowService.matches(landed, expected),
              model.settings.soloLayouts?[key] == layout else { throw Failure.wrongFrame }
        if expected != half {
            guard let receipt = owner.lastSoloMove, await owner.windows.undoLast(expectedMarker: receipt.marker).restored,
                  fixture.visible().first?.frame == half else { throw Failure.undo }
        } else if owner.lastSoloMove != nil { throw Failure.undo }
    }

    private static func constrainedWindow() async throws {
        let fixture = pair()
        fixture.state.withLock { $0.maximumWidth = 3800 }
        let (owner, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: screen)
        defer { owner.stop() }
        var layout = SoloLayout()
        layout.learn = true
        model.settings.setSoloLayout(layout, on: display)
        let key = display.id.storageKey
        owner.watch(fixture.visible(), display: display)
        fixture.remove(1)
        owner.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[1].element)
        for _ in 0..<100 where owner.pendingFills[key] != nil { try await Task.sleep(for: .milliseconds(40)) }
        guard owner.pendingFills[key] == nil,
              owner.workspaceStore[owner.workspaceKey(key)]?.recoveryPending == false,
              owner.soloObservers[key]?.watched == [fixture.windows[0]],
              let move = owner.lastSoloMove, move.frame.width == 3800,
              await owner.windows.undoLast(expectedMarker: move.marker).restored,
              fixture.visible().first?.frame == half else { throw Failure.undo }
        print("PASS: A constrained solo landing retains learning and Undo without retrying the old split")
    }

    private static func staleAndUnattended() async throws {
        let fixture = pair()
        fixture.remove(1)
        let (owner, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: screen)
        defer { owner.stop() }
        let key = display.id.storageKey
        let mouse = Mouse()
        owner.mouseDown = { mouse.down }
        var layout = SoloLayout()
        layout.learn = true
        layout.restoreOnOpen = true
        model.settings.setSoloLayout(layout, on: display)
        await owner.arm(fixture.visible(), on: display)
        guard let observer = owner.soloObservers[key] else { throw Failure.missedLearning }
        let window = fixture.windows[0]
        _ = fixture.write(third, window, false)
        observer.handle(kAXMovedNotification, element: window.element)
        guard !observer.adjusting else { throw Failure.unexpectedLearning }
        let stale = owner.windows.mutationContext.capture()
        mouse.down = true
        observer.handle(kAXMovedNotification, element: window.element)
        mouse.down = false
        guard !(await owner.restoreSolo(window, on: display, ticket: stale)) else { throw Failure.staleMove }
        owner.windows.mutationContext.supersedeLayouts(on: [key])
        try await Task.sleep(for: .milliseconds(1200))
        guard model.settings.soloLayouts?[key]?.apps.isEmpty == true else { throw Failure.unexpectedLearning }
        print("PASS: App-driven moves, stale layout tickets and interrupted drags cannot teach or reapply solo placement")
    }

    /// Remember Split on a lone window updates soloLayouts (replacing any stale solo entry and clearing legacy
    /// 1-window learnedSplits) so close recovery uses the remembered layout. Also verifies existing legacy pinned
    /// 1-window learnedSplits take precedence over stale soloLayouts on close.
    private static func rememberSplitUnifiesSoloAndCloseRecovery() async throws {
        // 1. Existing legacy state (stale soloLayouts = third, legacy pinned 1-window learnedSplit = remembered).
        let legacyWindows = pair()
        let (legacyOwner, legacyModel, legacyDisplay) = VerifySplitReopen.makeWatchers(fixture: legacyWindows, usable: screen)
        defer { legacyOwner.stop() }
        let legacyKey = legacyDisplay.id.storageKey
        var staleSolo = SoloLayout()
        staleSolo.remember(third, for: app, usable: screen)
        legacyModel.settings.setSoloLayout(staleSolo, on: legacyDisplay)
        legacyModel.settings.learnedSplits = [LearnedSplit(
            key: SplitKey(display: legacyKey, bundleIDs: [app]),
            slots: [Slot(bundleID: app, rect: UnitRect(remembered, in: screen))],
            updated: Date(), pinned: true)]
        legacyOwner.watch(legacyWindows.visible(), display: legacyDisplay)
        legacyWindows.remove(1)
        legacyOwner.watchers[legacyKey]?.handle(kAXUIElementDestroyedNotification, element: legacyWindows.windows[1].element)
        await eventually { legacyOwner.pendingFills[legacyKey] == nil }
        guard let legacyLanded = legacyWindows.visible().first?.frame,
              WindowService.matches(legacyLanded, remembered) else { throw Failure.wrongFrame }

        // 2. Remember Split on a lone window writes soloLayouts, clears stale solo + legacy 1-window split,
        //    succeeds even when learnedSplits is full of 50 pinned multi-window splits, and drives close recovery.
        let windows = ClosePriorityFixture([(app, remembered), ("fixture.peer", half.offsetBy(dx: 1920, dy: 0))],
                                           frontToBack: [0], usable: screen)
        let fixture = ExecutorFixture(windows)
        defer { fixture.watchers.stop() }
        var stale = SoloLayout()
        stale.remember(third, for: app, usable: screen)
        fixture.model.settings.setSoloLayout(stale, on: fixture.display)
        let fullMulti = (0..<(SplitMemory.capacity - 1)).map { i in
            LearnedSplit(key: SplitKey(display: fixture.key, bundleIDs: ["m.\(i)", "n.\(i)"]),
                         slots: [Slot(bundleID: "m.\(i)", rect: UnitRect(half, in: screen)),
                                 Slot(bundleID: "n.\(i)", rect: UnitRect(half.offsetBy(dx: 1920, dy: 0), in: screen))],
                         updated: Date(timeIntervalSinceReferenceDate: Double(i)), pinned: true)
        }
        let legacyKeyExec = SplitKey(display: fixture.key, bundleIDs: [app])
        fixture.model.settings.learnedSplits = fullMulti + [LearnedSplit(
            key: legacyKeyExec, slots: [Slot(bundleID: app, rect: UnitRect(third, in: screen))],
            updated: Date(), pinned: true)]

        let saved = await fixture.executor.execute(.rememberSplit(display: .index(1)), source: .menu)
        guard saved.ok,
              let storedRect = fixture.model.settings.soloLayout(on: fixture.display)?.apps[app],
              WindowService.matches(storedRect.absolute(in: screen), remembered),
              SplitMemory.lookup(legacyKeyExec, in: fixture.model.settings.learnedSplits) == nil,
              fixture.model.settings.learnedSplits.count == fullMulti.count else { throw Failure.commandFailed }

        // Put the app back in a 2-window group and close the peer: close recovery must restore `remembered`.
        _ = windows.write(CoordinateSpace.toAX(half, primaryHeight: screen.height), windows.windows[0], false)
        windows.state.withLock { $0.frontToBack = [windows.windows[0], windows.windows[1]] }
        fixture.watchers.watch(windows.visible(), display: fixture.display)
        windows.remove(1)
        fixture.watchers.watchers[fixture.key]?.handle(kAXUIElementDestroyedNotification, element: windows.windows[1].element)
        await eventually { fixture.watchers.pendingFills[fixture.key] == nil }
        guard WindowService.matches(fixture.frame(0), remembered) else { throw Failure.wrongFrame }
        print("PASS: Remember Split on one window updates soloLayouts, clears legacy 1-window splits, and drives close recovery")
    }

    /// Tile All Windows, Tile Evenly and Forget Split honour unified solo preferences (app frame, keep-in-place, display mode).
    private static func tileAndForgetRespectSoloPreferences() async throws {
        let windows = ClosePriorityFixture([(app, half)], frontToBack: [0], usable: screen)
        let fixture = ExecutorFixture(windows)
        defer { fixture.watchers.stop() }
        var events: [HelpEvent] = []
        fixture.executor.onEvent = { events.append($0) }

        // 1. Saved solo preference: Tile All Windows applies it; Tile Evenly fills the screen and keeps it saved.
        guard fixture.model.settings.rememberSolo(remembered, for: app, on: fixture.display) else { throw Failure.commandFailed }
        let tiled = await fixture.executor.execute(.tileWindows(display: .index(1)), source: .menu)
        guard tiled.ok, WindowService.matches(fixture.frame(0), remembered) else { throw Failure.wrongFrame }
        let evenly = await fixture.executor.execute(.tileEvenly(display: .index(1)), source: .menu)
        guard evenly.ok, WindowService.matches(fixture.frame(0), screen),
              fixture.model.settings.hasSoloPreference(for: app, on: fixture.display),
              events.last?.kind == .tiledEvenly(hasSplit: true) else { throw Failure.wrongFrame }

        // 2. Keep in place: Tile All Windows leaves the window untouched; Tile Evenly still fills the screen.
        _ = windows.write(CoordinateSpace.toAX(half, primaryHeight: screen.height), windows.windows[0], false)
        guard fixture.model.settings.keepSolo(app, on: fixture.display) else { throw Failure.commandFailed }
        let kept = await fixture.executor.execute(.tileWindows(display: .index(1)), source: .menu)
        guard kept.ok, WindowService.matches(fixture.frame(0), half) else { throw Failure.wrongFrame }
        let filled = await fixture.executor.execute(.tileEvenly(display: .index(1)), source: .menu)
        guard filled.ok, WindowService.matches(fixture.frame(0), screen) else { throw Failure.wrongFrame }

        // 3. Forget Split clears both soloLayouts and any legacy pinned 1-window split without emitting a stale
        //    splitForgotten Coach card; Tile All Windows then uses the display's solo mode, and unconfigured custom stays put.
        var displayMode = fixture.model.settings.soloLayout(on: fixture.display) ?? SoloLayout()
        displayMode.mode = .third
        fixture.model.settings.setSoloLayout(displayMode, on: fixture.display)
        let legacySoloKey = SplitKey(display: fixture.key, bundleIDs: [app])
        fixture.model.settings.learnedSplits = [LearnedSplit(
            key: legacySoloKey, slots: [Slot(bundleID: app, rect: UnitRect(remembered, in: screen))],
            updated: Date(), pinned: true)]
        events.removeAll()
        let forgotten = await fixture.executor.execute(.forgetSplit(display: .index(1)), source: .menu)
        guard forgotten.ok, !fixture.model.settings.hasSoloPreference(for: app, on: fixture.display),
              SplitMemory.lookup(legacySoloKey, in: fixture.model.settings.learnedSplits) == nil,
              !events.contains(where: { $0.kind == .splitForgotten }) else {
            throw Failure.commandFailed
        }
        let secondForget = await fixture.executor.execute(.forgetSplit(display: .index(1)), source: .menu)
        guard !secondForget.ok else { throw Failure.commandFailed }
        let defaulted = await fixture.executor.execute(.tileWindows(display: .index(1)), source: .menu)
        guard defaulted.ok, WindowService.matches(fixture.frame(0), third) else { throw Failure.wrongFrame }
        _ = windows.write(CoordinateSpace.toAX(half, primaryHeight: screen.height), windows.windows[0], false)
        var customMode = fixture.model.settings.soloLayout(on: fixture.display) ?? SoloLayout()
        guard customMode.apps.isEmpty, customMode.keepApps.isEmpty else { throw Failure.commandFailed }
        customMode.mode = .custom
        customMode.custom = nil
        fixture.model.settings.setSoloLayout(customMode, on: fixture.display)
        let unconfiguredCustom = await fixture.executor.execute(.tileWindows(display: .index(1)), source: .menu)
        guard unconfiguredCustom.ok, WindowService.matches(fixture.frame(0), half) else { throw Failure.wrongFrame }
        print("PASS: Tile All Windows, Tile Evenly and Forget Split honour unified single-window preferences")
    }

    /// Remember Split and Forget Split must not overwrite or wipe a solo preference when another window is covered or unreadable.
    private static func rememberAndForgetRejectCoveredOrUnreadWindows() async throws {
        // 1. Front window completely covers a peer on the display.
        let windows = ClosePriorityFixture([(app, screen), ("fixture.peer", custom)], frontToBack: [0, 1], usable: screen)
        let model = SettingsModel()
        model.settings.snapSeconds = 0
        let display = DisplayContext(
            id: DisplayID(vendor: 81, model: 82, serial: 83, uuid: nil), visibleFrame: screen,
            range: ColumnRange(minCols: 2, maxCols: 6, defaultCols: 6, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 6, gap: 0, padding: 0))
        let key = display.id.storageKey
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [.init(number: 1, key: key, bounds: display.frame)])
        }, workspaces: { [key: 1] })
        let allWindows: @Sendable (CGRect, CGFloat, Set<String>, [WindowRef]) -> ManagedWindowGroup = { _, _, _, _ in
            windows.windows.compactMap { ref in
                windows.read(ref).map { (ref, CoordinateSpace.fromAX($0, primaryHeight: screen.height)) }
            }
        }
        let service = WindowService(
            readFrame: windows.read, writeFrame: windows.write,
            visibleWindows: { _, _, _, retaining in windows.visible(retaining: retaining) },
            coveredWindows: allWindows, removalKind: windows.removal, mutationContext: context)
        let displays = DisplayService(settings: { model.settings }, displays: [display])
        let settingsFile = FileManager.default.temporaryDirectory.appending(path: "tessera-verify-solo-covered.json")
        let executor = CommandExecutor(model: model, displays: displays, windows: service, presenter: WindowPresenter(),
                                       store: SettingsStore(fileURL: settingsFile))
        defer { executor.splitWatcher.stop() }
        guard model.settings.rememberSolo(remembered, for: app, on: display) else { throw Failure.commandFailed }
        let rememberCovered = await executor.execute(.rememberSplit(display: .index(1)), source: .menu)
        let forgetCovered = await executor.execute(.forgetSplit(display: .index(1)), source: .menu)
        guard !rememberCovered.ok, !forgetCovered.ok,
              let kept = model.settings.soloLayout(on: display)?.apps[app],
              WindowService.matches(kept.absolute(in: screen), remembered) else { throw Failure.splitChanged }

        // 2. Unreadable app on the display (`skipped > 0`) must also refuse singleton Remember and Forget.
        let unreadWindows = ClosePriorityFixture([(app, half)], frontToBack: [0], usable: screen)
        let unreadFixture = ExecutorFixture(unreadWindows, unread: { [custom] })
        defer { unreadFixture.watchers.stop() }
        guard unreadFixture.model.settings.rememberSolo(remembered, for: app, on: unreadFixture.display) else {
            throw Failure.commandFailed
        }
        let rememberUnread = await unreadFixture.executor.execute(.rememberSplit(display: .index(1)), source: .menu)
        let forgetUnread = await unreadFixture.executor.execute(.forgetSplit(display: .index(1)), source: .menu)
        guard !rememberUnread.ok, !forgetUnread.ok,
              let keptUnread = unreadFixture.model.settings.soloLayout(on: unreadFixture.display)?.apps[app],
              WindowService.matches(keptUnread.absolute(in: screen), remembered) else { throw Failure.splitChanged }

        // 3. If the exposed window closes between scans and exposes an unrelated saved pair, Forget must not delete it.
        let replaced = ClosePriorityFixture([
            (app, screen), ("fixture.otherA", half), ("fixture.otherB", half.offsetBy(dx: 1920, dy: 0)),
        ], frontToBack: [0], usable: screen)
        let raceModel = SettingsModel()
        raceModel.settings.snapSeconds = 0
        raceModel.settings.tileIncludesCoveredWindows = true
        let otherPairKey = SplitKey(display: key, bundleIDs: ["fixture.otherA", "fixture.otherB"])
        raceModel.settings.learnedSplits = [LearnedSplit(
            key: otherPairKey,
            slots: [Slot(bundleID: "fixture.otherA", rect: UnitRect(half, in: screen)),
                    Slot(bundleID: "fixture.otherB", rect: UnitRect(half.offsetBy(dx: 1920, dy: 0), in: screen))],
            updated: Date(), pinned: true)]
        let raceService = WindowService(
            readFrame: replaced.read, writeFrame: replaced.write,
            visibleWindows: { _, _, _, _ in [(replaced.windows[0], screen)] },
            coveredWindows: { _, _, _, _ in
                [(replaced.windows[1], half), (replaced.windows[2], half.offsetBy(dx: 1920, dy: 0))]
            },
            removalKind: replaced.removal, mutationContext: context)
        let raceDisplays = DisplayService(settings: { raceModel.settings }, displays: [display])
        let raceExecutor = CommandExecutor(model: raceModel, displays: raceDisplays, windows: raceService,
                                           presenter: WindowPresenter(), store: SettingsStore(fileURL: settingsFile))
        defer { raceExecutor.splitWatcher.stop() }
        let forgetReplaced = await raceExecutor.execute(.forgetSplit(display: .index(1)), source: .menu)
        guard !forgetReplaced.ok,
              SplitMemory.lookup(otherPairKey, in: raceModel.settings.learnedSplits) != nil else {
            throw Failure.splitChanged
        }

        // 4. Starting a settings import during the complete-scan suspension must fail Remember and Forget cleanly.
        let importWindows = ClosePriorityFixture([(app, custom)], frontToBack: [0], usable: screen)
        let gate = Gate()
        let importModel = SettingsModel()
        importModel.settings.snapSeconds = 0
        let importService = WindowService(
            readFrame: importWindows.read, writeFrame: importWindows.write,
            visibleWindows: { _, _, _, _ in [(importWindows.windows[0], custom)] },
            coveredWindows: { _, _, _, _ in
                gate.pass()
                return [(importWindows.windows[0], custom)]
            },
            removalKind: importWindows.removal, mutationContext: context)
        let importDisplays = DisplayService(settings: { importModel.settings }, displays: [display])
        let importExecutor = CommandExecutor(model: importModel, displays: importDisplays, windows: importService,
                                             presenter: WindowPresenter(), store: SettingsStore(fileURL: settingsFile))
        defer { importExecutor.splitWatcher.stop() }
        guard importModel.settings.rememberSolo(remembered, for: app, on: display) else { throw Failure.commandFailed }
        for command in [Command.rememberSplit(display: .index(1)), Command.forgetSplit(display: .index(1))] {
            importModel.isReplacingSettings = false
            gate.arm()
            let task = Task { await importExecutor.execute(command, source: .menu) }
            await gate.waitUntilHolding()
            importModel.isReplacingSettings = true
            gate.release()
            let outcome = await task.value
            importModel.isReplacingSettings = false
            guard !outcome.ok,
                  let preserved = importModel.settings.soloLayout(on: display)?.apps[app],
                  WindowService.matches(preserved.absolute(in: screen), remembered) else {
                throw Failure.splitChanged
            }
        }
        print("PASS: Remember Split and Forget Split leave solo preferences intact when peers are covered, unreadable, replaced, or importing")
    }

    /// Tile Evenly on one window suppresses solo learning until undone or replaced by an explicit save.
    private static func tileEvenlySuppressesSoloLearningUntilUndone() async throws {
        let windows = ClosePriorityFixture([(app, remembered)], frontToBack: [0], usable: screen)
        let fixture = ExecutorFixture(windows)
        defer { fixture.watchers.stop() }
        let mouse = Mouse()
        fixture.watchers.mouseDown = { mouse.down }
        var layout = SoloLayout()
        layout.learn = true
        layout.remember(remembered, for: app, usable: screen)
        fixture.model.settings.setSoloLayout(layout, on: fixture.display)

        let evenly = await fixture.executor.execute(.tileEvenly(display: .index(1)), source: .menu)
        guard evenly.ok, WindowService.matches(fixture.frame(0), screen) else { throw Failure.wrongFrame }
        await eventually { fixture.watchers.soloObservers[fixture.key] != nil }
        guard let observer = fixture.watchers.soloObservers[fixture.key], !observer.learns else {
            throw Failure.unexpectedLearning
        }
        mouse.down = true
        _ = windows.write(CoordinateSpace.toAX(custom, primaryHeight: screen.height), windows.windows[0], false)
        observer.handle(kAXResizedNotification, element: windows.windows[0].element)
        observer.handle(kAXMovedNotification, element: windows.windows[0].element)
        mouse.down = false
        try await Task.sleep(for: .milliseconds(1200))
        guard let preserved = fixture.model.settings.soloLayout(on: fixture.display)?.apps[app],
              WindowService.matches(preserved.absolute(in: screen), remembered) else { throw Failure.unexpectedLearning }

        // Undoing Tile Evenly restores solo learning; redoing it suppresses solo learning again.
        guard await fixture.undo() else { throw Failure.undo }
        await eventually { fixture.watchers.soloObservers[fixture.key]?.learns == true }
        guard let resumed = fixture.watchers.soloObservers[fixture.key], resumed.learns else {
            throw Failure.missedLearning
        }
        _ = try await fixture.executor.redoLast()
        await eventually { fixture.watchers.soloObservers[fixture.key]?.learns == false }
        guard let suppressedAgain = fixture.watchers.soloObservers[fixture.key], !suppressedAgain.learns else {
            throw Failure.unexpectedLearning
        }
        // Forgetting the preference in Settings restores solo learning.
        var afterSettingsForget = fixture.model.settings
        afterSettingsForget.forgetSolo(app, on: fixture.display)
        fixture.model.settings = afterSettingsForget
        await eventually { fixture.watchers.soloObservers[fixture.key]?.learns == true }
        guard fixture.watchers.noLearn.isEmpty,
              let reenabled = fixture.watchers.soloObservers[fixture.key], reenabled.learns else {
            throw Failure.missedLearning
        }

        // Tile Evenly -> Tile All Windows -> Settings Forget -> Undo Tile All Windows must keep learning enabled.
        _ = windows.write(CoordinateSpace.toAX(remembered, primaryHeight: screen.height), windows.windows[0], false)
        guard fixture.model.settings.rememberSolo(remembered, for: app, on: fixture.display) else {
            throw Failure.commandFailed
        }
        let evenlyAgain = await fixture.executor.execute(.tileEvenly(display: .index(1)), source: .menu)
        guard evenlyAgain.ok, WindowService.matches(fixture.frame(0), screen) else { throw Failure.wrongFrame }
        let tiledAfterEvenly = await fixture.executor.execute(.tileWindows(display: .index(1)), source: .menu)
        guard tiledAfterEvenly.ok, WindowService.matches(fixture.frame(0), remembered) else { throw Failure.wrongFrame }
        var forgottenAfterTile = fixture.model.settings
        forgottenAfterTile.forgetSolo(app, on: fixture.display)
        fixture.model.settings = forgottenAfterTile
        guard await fixture.undo() else { throw Failure.undo }
        await eventually { fixture.watchers.soloObservers[fixture.key]?.learns == true }
        guard fixture.watchers.noLearn.isEmpty,
              let keptLearning = fixture.watchers.soloObservers[fixture.key], keptLearning.learns else {
            throw Failure.missedLearning
        }
        print("PASS: Tile Evenly on one window preserves the saved preference across hand resizes, Undo, Redo and Settings Forget")
    }

    /// Keep in Place during Tile All Windows must not discard active workspace reservations or minimised tracking.
    private static func keepInPlacePreservesWorkspaceReservations() async throws {
        let windows = ClosePriorityFixture([(app, half), ("fixture.reserved", half.offsetBy(dx: 1920, dy: 0))],
                                           frontToBack: [0], usable: screen)
        let fixture = ExecutorFixture(windows)
        defer { fixture.watchers.stop() }
        let origin = fixture.origin
        let reservedEntry = (window: windows.windows[1], frame: half.offsetBy(dx: 1920, dy: 0))
        fixture.watchers.minimisedWindows.initialNotice = { _ in nil }
        fixture.watchers.activeWorkspaceKeys[fixture.key] = origin
        fixture.watchers.workspaceStore.remember([(windows.windows[0], half)], at: origin,
                                                 topology: fixture.service.mutationContext.capture().topology, baselineAt: .now)
        fixture.watchers.workspaceStore.reserve([reservedEntry], at: origin)
        fixture.watchers.workspaceStore.trackRestore(reservedEntry.window, others: [windows.windows[0]], at: origin)
        fixture.watchers.minimisedWindows.add(reservedEntry.window, others: [windows.windows[0]], displayKey: fixture.key)
        guard fixture.model.settings.keepSolo(app, on: fixture.display) else { throw Failure.commandFailed }

        let result = await fixture.executor.execute(.tileWindows(display: .index(1)), source: .menu)
        guard result.ok, WindowService.matches(fixture.frame(0), half),
              fixture.watchers.workspaceStore[origin]?.reserved.contains(where: { $0.window == reservedEntry.window }) == true,
              fixture.watchers.workspaceStore[origin]?.restores.contains(where: { $0.window == reservedEntry.window }) == true,
              fixture.watchers.minimisedWindows.isWatching(reservedEntry.window) else {
            throw Failure.commandFailed
        }
        print("PASS: Keep in Place during Tile All Windows leaves active workspace reservations and minimised tracking intact")
    }

    /// A legacy 1-window learnedSplit must not stop startup from scanning covered peers and restoring a stacked 2-window split.
    private static func startupRestoresStackedPairDespiteLegacySoloSplit() async throws {
        let windows = ClosePriorityFixture([(app, screen), ("fixture.peer", custom)], frontToBack: [0, 1], usable: screen)
        let model = SettingsModel()
        model.settings.snapSeconds = 0
        let display = DisplayContext(
            id: DisplayID(vendor: 19501, model: 3678, serial: 1129796938, uuid: nil), visibleFrame: screen,
            range: ColumnRange(minCols: 3, maxCols: 6, defaultCols: 5, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 6, gap: 0, padding: 0))
        let key = display.id.storageKey
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [.init(number: 1, key: key, bounds: display.frame)])
        }, workspaces: { [key: 1] })
        let allWindows: @Sendable (CGRect, CGFloat, Set<String>, [WindowRef]) -> ManagedWindowGroup = { _, _, _, _ in
            windows.windows.compactMap { ref in
                windows.read(ref).map { (ref, CoordinateSpace.fromAX($0, primaryHeight: screen.height)) }
            }
        }
        let service = WindowService(
            readFrame: windows.read, writeFrame: windows.write,
            visibleWindows: { _, _, _, retaining in windows.visible(retaining: retaining) },
            coveredWindows: allWindows, removalKind: windows.removal, mutationContext: context)
        let displays = DisplayService(settings: { model.settings }, displays: [display])
        let watchers = SplitWatchers(windows: service, displays: displays, model: model)
        defer { watchers.stop() }

        let legacySolo = LearnedSplit(
            key: SplitKey(display: key, bundleIDs: [app]),
            slots: [Slot(bundleID: app, rect: UnitRect(remembered, in: screen))],
            updated: Date(timeIntervalSinceReferenceDate: 1), pinned: true)
        let pairSplit = LearnedSplit(
            key: SplitKey(display: key, bundleIDs: [app, "fixture.peer"]),
            slots: [Slot(bundleID: app, rect: UnitRect(half, in: screen)),
                    Slot(bundleID: "fixture.peer", rect: UnitRect(half.offsetBy(dx: 1920, dy: 0), in: screen))],
            updated: Date(timeIntervalSinceReferenceDate: 2))
        model.settings.learnedSplits = [legacySolo, pairSplit]

        await watchers.restoreKnownGroups()
        let first = CoordinateSpace.fromAX(windows.read(windows.windows[0])!, primaryHeight: screen.height)
        let second = CoordinateSpace.fromAX(windows.read(windows.windows[1])!, primaryHeight: screen.height)
        guard WindowService.matches(first, half),
              WindowService.matches(second, half.offsetBy(dx: 1920, dy: 0)) else { throw Failure.wrongFrame }
        print("PASS: Startup restores a stacked multi-window split even when a legacy 1-window split exists for the front app")
    }
}
