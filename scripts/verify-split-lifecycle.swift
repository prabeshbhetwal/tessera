import AppKit
import os
import TesseraCore

private typealias Group = [(window: WindowRef, frame: CGRect)]

private final class LifecycleFixture: Sendable {
    struct State {
        var frames: [CGWindowID: CGRect]
        var visible: [WindowRef]
        var gateRemoval = false
        var removalStarted = false
        var removed: [CGWindowID: Bool] = [:]
        var gateVisible = false
        var visibleStarted = false
    }
    let state: OSAllocatedUnfairLock<State>
    let primaryHeight: CGFloat
    let resumeRemoval = DispatchSemaphore(value: 0)
    let resumeVisible = DispatchSemaphore(value: 0)
    init(_ group: Group, primaryHeight: CGFloat) {
        self.primaryHeight = primaryHeight
        state = OSAllocatedUnfairLock(initialState: State(
            frames: Dictionary(uniqueKeysWithValues: group.map {
                ($0.window.windowID!, CoordinateSpace.toAX($0.frame, primaryHeight: primaryHeight))
            }), visible: group.map(\.window)))
    }
    func read(_ window: WindowRef) -> CGRect? { state.withLock { $0.frames[window.windowID!] } }
    func write(_ goal: CGRect, _ window: WindowRef, _ crossing: Bool) -> Bool {
        state.withLock { $0.frames[window.windowID!] = goal }
        return true
    }
    func visible() -> Group {
        state.withLock { state in state.visible.reversed().compactMap { window in
            state.frames[window.windowID!].map {
                (window, CoordinateSpace.fromAX($0, primaryHeight: primaryHeight))
            }
        } }
    }
    func queryVisible() -> Group {
        let snapshot = visible()
        let gated = state.withLock { state in
            guard state.gateVisible else { return false }
            state.gateVisible = false
            state.visibleStarted = true
            return true
        }
        if gated { _ = resumeVisible.wait(timeout: .now() + 3) }
        return snapshot
    }
    func removal(_ window: WindowRef) -> Bool? {
        let gated = state.withLock { state in
            guard state.gateRemoval else { return false }
            state.gateRemoval = false
            state.removalStarted = true
            return true
        }
        guard gated else { return state.withLock { $0.removed[window.windowID!] } }
        _ = resumeRemoval.wait(timeout: .now() + 3)
        return false
    }
}

enum VerifySplitLifecycle {
    @MainActor static func run() async throws {
        let model = SettingsModel()
        model.settings.snapSeconds = 0
        let display = DisplayContext(
            id: DisplayID(vendor: 91, model: 92, serial: 93, uuid: nil),
            visibleFrame: CGRect(x: 0, y: 0, width: 3840, height: 1000),
            range: ColumnRange(minCols: 2, maxCols: 6, defaultCols: 3, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 3, gap: 0, padding: 0))
        let bundleIDs = ["test.dia", "test.chat", "test.claude"]
        let refs: [WindowRef] = (0..<3).map { index in
            let pid: pid_t = index == 2 ? ProcessInfo.processInfo.processIdentifier : 0
            return WindowRef(element: AXUIElementCreateApplication(pid), pid: pid,
                             windowID: CGWindowID(123470 + index), bundleID: bundleIDs[index])
        }
        let group: Group = [(refs[0], CGRect(x: 0, y: 0, width: 1796, height: 1000)),
                            (refs[1], CGRect(x: 1796, y: 0, width: 1101, height: 1000)),
                            (refs[2], CGRect(x: 2897, y: 0, width: 943, height: 1000))]
        let fixture = LifecycleFixture(group, primaryHeight: 1000)
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [.init(number: 1, key: display.id.storageKey, bounds: display.frame)])
        }, workspaces: { [display.id.storageKey: 1] })
        let windows = WindowService(readFrame: fixture.read, writeFrame: fixture.write,
                                    visibleWindows: { _, _, _, _ in fixture.queryVisible() }, removalKind: fixture.removal,
                                    mutationContext: context)
        let displays = DisplayService(settings: { model.settings }, displays: [display])
        let watchers = SplitWatchers(windows: windows, displays: displays, model: model)
        let key = SplitKey(display: display.id.storageKey, bundleIDs: [refs[0].bundleID, refs[1].bundleID])
        let saved = LearnedSplit(key: key, slots: [
            Slot(bundleID: "test.dia", rect: UnitRect(x: 0, y: 0, width: 2284.0 / 3840, height: 1)),
            Slot(bundleID: "test.chat", rect: UnitRect(x: 2284.0 / 3840, y: 0, width: 1556.0 / 3840, height: 1))
        ], updated: Date(timeIntervalSinceReferenceDate: 123))
        model.settings.learnedSplits = [saved]
        watchers.watch(group, display: display)
        try await Task.sleep(for: .milliseconds(350))
        fixture.state.withLock { $0.visible = Array(refs.prefix(2)) }
        for _ in 0..<4 { await watchers.arm(fixture.visible(), on: display) }
        guard watchers.watchers[display.id.storageKey]?.watched.contains(refs[2]) == true else {
            throw Failure.membershipLostBeforeTermination
        }
        print("PASS: Unknown disappearance preserves membership after fast retries exhaust")
        fixture.state.withLock { $0.removed[refs[2].windowID!] = false }
        watchers.applicationTerminated(refs[2].pid)
        let expected = CGRect(x: 0, y: 0, width: 2284, height: 1000)
        for _ in 0..<40 {
            if fixture.visible().contains(where: { $0.window == refs[0] && $0.frame == expected }) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        defer { watchers.stop() }
        guard fixture.visible().contains(where: { $0.window == refs[0] && $0.frame == expected }),
              fixture.visible().contains(where: { $0.window == refs[1] && WindowService.matches($0.frame, CGRect(x: 2284, y: 0, width: 1556, height: 1000)) }),
              model.settings.learnedSplits == [saved] else { throw Failure.pairNotRecovered }
        print("PASS: Late app termination restores the remembered pair in inverted MRU order")

        let pair = fixture.visible()
        watchers.cancelPendingWork()
        watchers.closedOutOf["test.claude"] = nil
        watchers.watch(group, display: display)
        watchers.watchers[display.id.storageKey]?.closed()  // AX destruction arrives before Workspace termination
        watchers.applicationTerminated(refs[2].pid)
        guard watchers.closedOutOf["test.claude"]?[display.id.storageKey] == Array(refs.prefix(2)) else {
            throw Failure.earlyTerminationContextLost
        }
        print("PASS: AX destruction before Workspace termination preserves immediate-reopen context")

        watchers.watch(pair, display: display)
        let child = watchers.watchers[display.id.storageKey]!
        child.handle(kAXUIElementDestroyedNotification, element: refs[2].element)
        guard child.watches(pair) else { throw Failure.staleCallbackClosedNewGroup }
        print("PASS: A queued callback for the old Claude window cannot close the replacement pair")

        watchers.cancelPendingWork()
        watchers.watch(group, display: display)
        fixture.state.withLock { $0.gateRemoval = true }
        let staleRead = Task { await watchers.arm(pair, on: display) }
        for _ in 0..<100 {
            if fixture.state.withLock({ $0.removalStarted }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(fixture.state.withLock { $0.removalStarted }, "The controlled AX read never began")
        watchers.watch(pair, display: display)
        fixture.resumeRemoval.signal()
        await staleRead.value
        guard child.watches(pair) else { throw Failure.staleReadClosedNewGroup }
        print("PASS: A stale re-arm result cannot close a newer watch")

        watchers.watch(group, display: display)
        fixture.state.withLock { $0.gateVisible = true }
        let staleList = Task { await watchers.readAndArm(display) }
        for _ in 0..<100 {
            if fixture.state.withLock({ $0.visibleStarted }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(fixture.state.withLock { $0.visibleStarted }, "The controlled window-list read never began")
        watchers.watch(pair, display: display)
        fixture.resumeVisible.signal()
        await staleList.value
        guard child.watches(pair) else { throw Failure.staleListReplacedNewGroup }
        print("PASS: A window-list snapshot captured before a newer watch cannot replace it")

        func reset(_ visible: [WindowRef]) {
            watchers.cancelPendingWork()
            fixture.state.withLock { state in
                state.frames = Dictionary(uniqueKeysWithValues: group.map {
                    ($0.window.windowID!, CoordinateSpace.toAX($0.frame, primaryHeight: fixture.primaryHeight))
                })
                state.visible = visible
                state.visibleStarted = false
                state.removed[refs[2].windowID!] = false
            }
            watchers.watch(group, display: display)
        }
        func pairRecovered() -> Bool {
            let visible = fixture.visible()
            return visible.contains { $0.window == refs[0] && WindowService.matches($0.frame, expected) }
                && visible.contains { $0.window == refs[1] && WindowService.matches($0.frame, CGRect(x: 2284, y: 0, width: 1556, height: 1000)) }
        }
        reset(refs)
        watchers.applicationTerminated(refs[2].pid)
        try await Task.sleep(for: .milliseconds(1150))  // beyond the old three-look 900 ms limit
        fixture.state.withLock { $0.visible = Array(refs.prefix(2)) }
        for _ in 0..<80 {
            if pairRecovered() { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard pairRecovered() else { throw Failure.delayedDisappearanceLost }
        print("PASS: Window-list disappearance after the old retry limit still restores the saved pair")

        reset([])
        watchers.applicationTerminated(refs[2].pid)
        try await Task.sleep(for: .milliseconds(400))
        fixture.state.withLock { $0.visible = Array(refs.prefix(2)) }
        for _ in 0..<80 {
            if pairRecovered() { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard pairRecovered() else { throw Failure.transientReadLost }
        print("PASS: A transient empty survivor query retries rather than discarding recovery")

        reset([refs[0]])
        watchers.applicationTerminated(refs[2].pid)
        try await Task.sleep(for: .milliseconds(400))
        guard fixture.visible().first?.frame == group[0].frame else { throw Failure.unconfirmedMemberFilled }
        fixture.state.withLock { $0.visible = Array(refs.prefix(2)) }
        for _ in 0..<80 {
            if pairRecovered() { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard pairRecovered() else { throw Failure.transientReadLost }
        print("PASS: One confirmed quit cannot consume another temporarily unavailable member's space")

        reset(Array(refs.prefix(2)))
        fixture.state.withLock { $0.gateVisible = true }
        watchers.applicationTerminated(refs[2].pid)
        for _ in 0..<100 {
            if fixture.state.withLock({ $0.visibleStarted }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(fixture.state.withLock { $0.visibleStarted }, "The recovery read never began")
        model.settings.splitFillsClosedGap = false
        fixture.resumeVisible.signal()
        try await Task.sleep(for: .milliseconds(650))
        guard !pairRecovered() else { throw Failure.staleSettingsMoved }
        model.settings.splitFillsClosedGap = true
        print("PASS: Disabling recovery during an AX read prevents stale-policy writes")

        model.settings.splitOnCloseKeepsRunning = .leaveSpace
        reset(Array(refs.prefix(2)))
        fixture.state.withLock { $0.gateVisible = true }
        watchers.applicationTerminated(refs[2].pid)
        for _ in 0..<100 {
            if fixture.state.withLock({ $0.visibleStarted }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(fixture.state.withLock { $0.visibleStarted }, "The close-policy read never began")
        model.settings.splitOnCloseKeepsRunning = .retile
        fixture.resumeVisible.signal()
        for _ in 0..<80 {
            if pairRecovered() { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard pairRecovered() else { throw Failure.staleClosePolicySkipped }
        print("PASS: Enabling close recovery during an AX read re-plans before the old leave-space exit")

        reset(Array(refs.prefix(2)))
        watchers.watchers[display.id.storageKey]?.stop()
        fixture.state.withLock { $0.removed[refs[2].windowID!] = true }
        watchers.fillSoon(group, displayKey: display.id.storageKey, minimised: true)
        try await Task.sleep(for: .milliseconds(100))
        model.settings.splitOnMinimise = .leaveSpace
        try await Task.sleep(for: .milliseconds(450))
        guard !pairRecovered() else { throw Failure.disabledMinimiseMoved }
        model.settings.splitOnMinimise = .retile
        print("PASS: Disabling minimise filling before the queued look prevents recovery writes")

        reset(Array(refs.prefix(2)))
        watchers.applicationTerminated(refs[2].pid)
        try await Task.sleep(for: .milliseconds(100))
        watchers.cancelPendingWork()
        try await Task.sleep(for: .milliseconds(450))
        guard !pairRecovered(), watchers.ownMoves == 0, model.settings.learnedSplits == [saved] else {
            throw Failure.cancelledRecoveryMoved
        }
        print("PASS: Undo-style cancellation prevents queued recovery writes")

        reset(Array(refs.prefix(2)))
        model.settings.excludedBundleIDs = ["test.claude"]
        try await Task.sleep(for: .milliseconds(350))
        await watchers.arm(fixture.visible(), on: display)
        guard child.watches(fixture.visible()) else { throw Failure.exclusionRetainedOldMember }
        watchers.applicationTerminated(refs[2].pid)
        try await Task.sleep(for: .milliseconds(400))
        guard !pairRecovered() else { throw Failure.excludedQuitMoved }
        print("PASS: Excluding an old member retires it without a later quit moving the remaining group")

        // Consecutive minimisations under Leave Space must accumulate and commit every minimised member before stopping.
        try await verifyConsecutiveLeaveSpaceMinimisations()
        // Off-main displayKeys pruning drops only stale newcomers on moved displays and ignores superseded/cancelled looks.
        try await verifyOffMainStaleNewcomerPruning()
        try await verifyJoinAdmitsOnlyAnnouncedWindow()
    }

    @MainActor private static func verifyConsecutiveLeaveSpaceMinimisations() async throws {
        let model = SettingsModel()
        model.settings.snapSeconds = 0
        model.settings.splitOnMinimise = .leaveSpace
        let display = DisplayContext(
            id: DisplayID(vendor: 94, model: 95, serial: 96, uuid: nil),
            visibleFrame: CGRect(x: 0, y: 0, width: 3000, height: 1000),
            range: ColumnRange(minCols: 2, maxCols: 6, defaultCols: 3, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 3, gap: 0, padding: 0))
        let displayKey = display.id.storageKey
        let miniRefs: [WindowRef] = (0..<3).map { index in
            let pid = pid_t(982_000 + index)
            return WindowRef(element: AXUIElementCreateApplication(pid), pid: pid,
                             windowID: CGWindowID(923_400 + index), bundleID: "test.mini.\(index)")
        }
        let miniGroup: Group = [
            (miniRefs[0], CGRect(x: 0, y: 0, width: 1000, height: 1000)),
            (miniRefs[1], CGRect(x: 1000, y: 0, width: 1000, height: 1000)),
            (miniRefs[2], CGRect(x: 2000, y: 0, width: 1000, height: 1000)),
        ]
        let fixture = LifecycleFixture(miniGroup, primaryHeight: 1000)
        let space = OSAllocatedUnfairLock(initialState: UInt64(1))
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [.init(number: 1, key: displayKey, bounds: display.frame)])
        }, workspaces: { [displayKey: space.withLock { $0 }] })
        let windows = WindowService(readFrame: fixture.read, writeFrame: fixture.write,
                                    visibleWindows: { _, _, _, _ in fixture.queryVisible() },
                                    removalKind: fixture.removal, mutationContext: context)
        let displays = DisplayService(settings: { model.settings }, displays: [display])
        let watchers = SplitWatchers(windows: windows, displays: displays, model: model)
        defer { watchers.stop() }
        let origin = watchers.workspaceKey(displayKey)

        // 1. Synchronous consecutive minimisations coalesce and reserve both members.
        watchers.watch(miniGroup, display: display)
        let watcher = watchers.watchers[displayKey]!
        fixture.state.withLock { $0.visible = [miniRefs[2]]; $0.removed = [923_400: true, 923_401: true] }
        watcher.handle(kAXWindowMiniaturizedNotification, element: miniRefs[0].element)
        watcher.handle(kAXWindowMiniaturizedNotification, element: miniRefs[1].element)
        for _ in 0..<80 {
            if watcher.watched.isEmpty && !watcher.isReservingMinimised { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let syncReserved = watchers.workspaceStore[origin]?.reserved.map(\.window) ?? []
        let syncRestores = watchers.workspaceStore[origin]?.restores.map(\.window) ?? []
        guard watcher.watched.isEmpty, !watcher.isReservingMinimised,
              syncReserved.contains(miniRefs[0]), syncReserved.contains(miniRefs[1]),
              syncRestores.contains(miniRefs[0]), syncRestores.contains(miniRefs[1]) else {
            throw Failure.consecutiveMinimiseLostSlot
        }

        // 2. A second minimisation arriving while the first reservation is in flight (plus an adjustment cancel)
        //    must still commit both slots before the watcher stops.
        watchers.workspaceStore.removeAll()
        watchers.watch(miniGroup, display: display)
        let originalReserve = watcher.onReserveMinimised
        var firstEntered = false
        var releaseFirst: CheckedContinuation<Void, Never>?
        var callCount = 0
        watcher.onReserveMinimised = { refs, key in
            callCount += 1
            if callCount == 1 {
                firstEntered = true
                await withCheckedContinuation { continuation in
                    releaseFirst = continuation
                }
            }
            await originalReserve?(refs, key)
        }
        watcher.handle(kAXWindowMiniaturizedNotification, element: miniRefs[0].element)
        for _ in 0..<80 where !firstEntered {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard firstEntered else { throw Failure.consecutiveMinimiseLostSlot }
        watcher.cancelAdjustment()
        watcher.handle(kAXWindowMiniaturizedNotification, element: miniRefs[1].element)
        releaseFirst?.resume()
        for _ in 0..<80 {
            if watcher.watched.isEmpty && !watcher.isReservingMinimised { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        watcher.onReserveMinimised = originalReserve
        let asyncReserved = watchers.workspaceStore[origin]?.reserved.map(\.window) ?? []
        let asyncRestores = watchers.workspaceStore[origin]?.restores.map(\.window) ?? []
        guard watcher.watched.isEmpty, !watcher.isReservingMinimised,
              asyncReserved.contains(miniRefs[0]), asyncReserved.contains(miniRefs[1]),
              asyncRestores.contains(miniRefs[0]), asyncRestores.contains(miniRefs[1]) else {
            throw Failure.consecutiveMinimiseLostSlot
        }
        // A reservation may finish before the second event while re-arm still waits.
        watchers.workspaceStore.removeAll()
        fixture.state.withLock { $0.visible = [miniRefs[1], miniRefs[2]]; $0.removed = [923_400: true] }
        watchers.watch(miniGroup, display: display)
        watcher.handle(kAXWindowMiniaturizedNotification, element: miniRefs[0].element)
        for _ in 0..<30 where watcher.isReservingMinimised { try await Task.sleep(for: .milliseconds(5)) }
        guard !watcher.isReservingMinimised, watcher.watched.contains(miniRefs[1]) else {
            throw Failure.consecutiveMinimiseLostSlot
        }
        watchers.snapshotActiveWorkspaces()
        guard watchers.workspaceStore[origin]?.reserved.contains(where: { $0.window == miniRefs[0] }) == true
        else { throw Failure.consecutiveMinimiseLostSlot }
        // Restore and minimise the first window again before re-arm. Its second event needs a fresh reservation.
        watchers.restoredWindow(miniRefs[0])
        guard watchers.workspaceStore[origin]?.restores.contains(where: { $0.window == miniRefs[0] }) == false
        else { throw Failure.consecutiveMinimiseLostSlot }
        watcher.handle(kAXWindowMiniaturizedNotification, element: miniRefs[0].element)
        fixture.state.withLock { $0.visible = [miniRefs[2]]; $0.removed[923_401] = true }
        watcher.handle(kAXWindowMiniaturizedNotification, element: miniRefs[1].element)
        for _ in 0..<80 where watcher.isReservingMinimised { try await Task.sleep(for: .milliseconds(10)) }
        let delayedRestores = watchers.workspaceStore[origin]?.restores.map(\.window) ?? []
        guard Set(delayedRestores.compactMap(\.windowID)) == [923_400, 923_401] else {
            throw Failure.consecutiveMinimiseLostSlot
        }
        print("PASS: Consecutive minimisations preserve both slots before, during and after the first reservation")
        // Capture the old watch when switching to a new Space. Its baseline still includes both minimised tiles.
        space.withLock { $0 = 2 }
        context.invalidateTopology(spaceNotification: true)
        guard watchers.rememberWorkspace(Array(miniGroup.suffix(1)), display: display),
              Set(watchers.workspaceStore[origin]?.reserved.compactMap(\.window.windowID) ?? []) == [923_400, 923_401]
        else { throw Failure.consecutiveMinimiseLostSlot }
        print("PASS: Changing Space preserves the old workspace's minimisation reservations")

        watchers.stop()
        model.settings.splitTilesNewWindow = false
        let passiveMonitor = WindowLifecycleMonitor(windowSnapshot: { _ in [42: [10]] },
                                                    reconcileInterval: .zero, minReconcileInterval: .zero)
        let passive = SplitWatchers(windows: windows, displays: displays, model: model, lifecycle: passiveMonitor)
        defer { passive.stop() }
        for id in 1...300 { passiveMonitor.created(42, windowID: CGWindowID(id)) }
        passive.checkMissingWindows()
        for _ in 0..<80 where passiveMonitor.isReconciling { try await Task.sleep(for: .milliseconds(5)) }
        guard passiveMonitor.windowIDs(42) == [10] else { throw Failure.passiveReconcile }
        print("PASS: The lifecycle timer prunes stale IDs while focus remains unchanged")

        model.settings.splitTilesNewWindow = true
        let startupReads = OSAllocatedUnfairLock(initialState: 0)
        let startupWindows = WindowService(
            visibleWindows: { _, _, _, _ in startupReads.withLock { $0 += 1 }; return [] }, mutationContext: context)
        let startup = SplitWatchers(windows: startupWindows, displays: displays, model: model)
        defer { startup.stop() }
        startup.scheduleRestoration()
        try await Task.sleep(for: .milliseconds(50))
        _ = await model.refreshLoginStatus(expectedInitial: false) { .enabled }
        await startup.startupRestore?.value
        guard startupReads.withLock({ $0 }) == 1 else { throw Failure.startupLoginSync }
        print("PASS: Deferred login-item synchronisation leaves startup restoration running")
    }

    @MainActor private static func verifyOffMainStaleNewcomerPruning() async throws {
        let model = SettingsModel()
        model.settings.snapSeconds = 0
        let displayA = DisplayContext(
            id: DisplayID(vendor: 97, model: 98, serial: 99, uuid: nil),
            visibleFrame: CGRect(x: 0, y: 0, width: 2000, height: 1000),
            range: ColumnRange(minCols: 2, maxCols: 4, defaultCols: 2, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 2, gap: 0, padding: 0))
        let displayB = DisplayContext(
            id: DisplayID(vendor: 97, model: 98, serial: 100, uuid: nil),
            visibleFrame: CGRect(x: 2000, y: 0, width: 2000, height: 1000),
            range: ColumnRange(minCols: 2, maxCols: 4, defaultCols: 2, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 2, gap: 0, padding: 0))
        let keyA = displayA.id.storageKey, keyB = displayB.id.storageKey
        let watchedRefs: [WindowRef] = (0..<2).map { index in
            let pid = pid_t(983_000 + index)
            return WindowRef(element: AXUIElementCreateApplication(pid), pid: pid,
                             windowID: CGWindowID(924_000 + index), bundleID: "test.watch.\(index)")
        }
        let groupA: Group = [
            (watchedRefs[0], CGRect(x: 0, y: 0, width: 1000, height: 1000)),
            (watchedRefs[1], CGRect(x: 1000, y: 0, width: 1000, height: 1000)),
        ]
        let fixture = LifecycleFixture(groupA, primaryHeight: 1000)
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [
                .init(number: 1, key: keyA, bounds: displayA.frame),
                .init(number: 2, key: keyB, bounds: displayB.frame),
            ])
        }, workspaces: { [keyA: 1, keyB: 2] })
        let windows = WindowService(readFrame: fixture.read, writeFrame: fixture.write,
                                    visibleWindows: { _, _, _, _ in fixture.queryVisible() },
                                    removalKind: fixture.removal, mutationContext: context)
        let displays = DisplayService(settings: { model.settings }, displays: [displayA, displayB])
        let watchers = SplitWatchers(windows: windows, displays: displays, model: model)
        defer { watchers.stop() }
        watchers.watch(groupA, display: displayA)

        final class Gate: Sendable {
            private let state = OSAllocatedUnfairLock(initialState: (
                entered: false,
                continuation: Optional<CheckedContinuation<[CGWindowID: String], Never>>.none
            ))
            var entered: Bool { state.withLock { $0.entered } }
            func wait() async -> [CGWindowID: String] {
                await withCheckedContinuation { continuation in
                    state.withLock {
                        $0.entered = true
                        $0.continuation = continuation
                    }
                }
            }
            func resume(_ map: [CGWindowID: String]) {
                let continuation = state.withLock { state -> CheckedContinuation<[CGWindowID: String], Never>? in
                    let value = state.continuation
                    state.continuation = nil
                    state.entered = false
                    return value
                }
                continuation?.resume(returning: map)
            }
        }

        let gate = Gate()
        watchers.locateDisplayKeys = { _, _ in await gate.wait() }
        let joinPID: pid_t = -983
        let creationOrigin = context.capture()
        context.supersedeLayouts(on: [keyA, keyB])
        watchers.lifecycle.created(joinPID, windowID: 92500, origin: creationOrigin)
        guard watchers.pendingJoins[joinPID] == nil else { throw Failure.staleNewcomerPruningFailed }
        print("PASS: Delayed AX window creation cannot rebase on a newer explicit layout")
        let olderReceipt = context.capture()
        context.supersedeLayouts(on: [keyA])
        let newerReceipt = context.capture()
        precondition(!context.isCurrent(olderReceipt, on: [keyA]) && context.isCurrent(olderReceipt, on: [keyB]))
        watchers.lifecycle.created(joinPID, windowID: 92501, origin: newerReceipt)
        let currentJoinID = watchers.pendingJoinIDs[joinPID]
        watchers.lifecycle.created(joinPID, windowID: 92509, origin: olderReceipt)
        guard currentJoinID != nil, watchers.pendingJoinIDs[joinPID] == currentJoinID,
              watchers.pendingNewWindows[joinPID] == [92501] else { throw Failure.staleNewcomerPruningFailed }
        print("PASS: An older unscoped AX receipt preserves the newer join even when another display's ticket remains current")
        watchers.joinSoon(pid: joinPID, launched: false, windowCreated: true, createdWindowID: 92502)
        // Bump layout epoch on display A only, then trigger a third creation.
        context.supersedeLayouts(on: [keyA])
        watchers.joinSoon(pid: joinPID, launched: false, windowCreated: true, createdWindowID: 92503)
        for _ in 0..<80 where !gate.entered { try await Task.sleep(for: .milliseconds(10)) }
        guard gate.entered else { throw Failure.staleNewcomerPruningFailed }
        gate.resume([92501: keyA, 92502: keyB])
        for _ in 0..<80 where watchers.pendingStaleNewWindows[joinPID] != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard watchers.pendingNewWindows[joinPID] == [92502, 92503] else {
            throw Failure.staleNewcomerPruningFailed
        }

        // Cancel while another off-main lookup is in flight: late completion must not mutate cleared state.
        context.supersedeLayouts(on: [keyB])
        watchers.joinSoon(pid: joinPID, launched: false, windowCreated: true, createdWindowID: 92504)
        for _ in 0..<80 where !gate.entered { try await Task.sleep(for: .milliseconds(10)) }
        guard gate.entered else { throw Failure.staleNewcomerPruningFailed }
        watchers.cancelPendingWork(includingLooks: true)
        gate.resume([92502: keyB, 92503: keyB])
        try await Task.sleep(for: .milliseconds(40))
        guard watchers.pendingNewWindows[joinPID] == nil, watchers.pendingJoins[joinPID] == nil else {
            throw Failure.staleNewcomerPruningFailed
        }
        // A failed location read must not let ID 92505 through the next replacement after the same layout bump.
        watchers.joinSoon(pid: joinPID, launched: false, windowCreated: true, createdWindowID: 92505)
        context.supersedeLayouts(on: [keyA])
        watchers.joinSoon(pid: joinPID, launched: false, windowCreated: true, createdWindowID: 92506)
        for _ in 0..<80 where !gate.entered { try await Task.sleep(for: .milliseconds(10)) }
        guard gate.entered else { throw Failure.staleNewcomerPruningFailed }
        gate.resume([:])
        for _ in 0..<80 where watchers.pendingStaleNewWindows[joinPID] != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        watchers.joinSoon(pid: joinPID, launched: false, windowCreated: true, createdWindowID: 92507)
        guard watchers.pendingNewWindows[joinPID] == [92506, 92507],
              watchers.supersededNewWindows[joinPID]?[92505] == [keyA] else {
            throw Failure.staleNewcomerPruningFailed
        }
        print("PASS: Off-main displayKeys prunes stale newcomers after a missing lookup and honours cancellation")
    }

    @MainActor private static func verifyJoinAdmitsOnlyAnnouncedWindow() async throws {
        let model = SettingsModel()
        model.settings.snapSeconds = 0
        model.settings.splitNewWindowWait = 0
        let frames = [
            CGRect(x: 0, y: 0, width: 1000, height: 1000), CGRect(x: 1000, y: 0, width: 1000, height: 1000),
            CGRect(x: 2000, y: 0, width: 1000, height: 1000), CGRect(x: 3000, y: 0, width: 1000, height: 1000),
            CGRect(x: 350, y: 0, width: 700, height: 900), CGRect(x: 2350, y: 0, width: 700, height: 900),
        ]
        let pid: pid_t = 984_000
        let group = frames.enumerated().map { index, frame -> (window: WindowRef, frame: CGRect) in
            let appPID = index >= 4 ? pid : pid + pid_t(index) + 1
            return (WindowRef(element: AXUIElementCreateApplication(appPID), pid: appPID,
                              windowID: CGWindowID(930_000 + index), bundleID: "test.join.\(appPID)"), frame)
        }
        let screens = (0..<2).map { index in
            DisplayContext(id: DisplayID(vendor: 94, model: 95, serial: UInt32(100 + index), uuid: nil),
                           visibleFrame: CGRect(x: index * 2000, y: 0, width: 2000, height: 1000),
                           range: ColumnRange(minCols: 2, maxCols: 4, defaultCols: 3, maxRows: 2, isPortrait: false),
                           profile: DisplayProfile(columns: 3, gap: 0, padding: 0))
        }
        let fixture = LifecycleFixture(group, primaryHeight: 1000)
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: screens.enumerated().map { index, screen in
                .init(number: CGDirectDisplayID(index + 1), key: screen.id.storageKey, bounds: screen.frame)
            })
        }, workspaces: { [screens[0].id.storageKey: 1, screens[1].id.storageKey: 2] })
        let windows = WindowService(readFrame: fixture.read, writeFrame: fixture.write,
                                    visibleWindows: { frame, _, _, _ in fixture.queryVisible().filter {
                                        frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
                                    } }, removalKind: fixture.removal, mutationContext: context)
        let displays = DisplayService(settings: { model.settings }, displays: screens)
        let probe = SplitWatchers.ProcessProbe(onScreenWindows: { [pid: [930_004, 930_005]] },
                                               hiddenPIDs: { [] }, appInfo: { _ in ("test.join.984000", false, true) })
        let watchers = SplitWatchers(windows: windows, displays: displays, model: model, probe: probe)
        defer { watchers.stop() }
        watchers.watch(Array(group[0..<2]), display: screens[0])
        watchers.watch(Array(group[2..<4]), display: screens[1])
        let early = context.capture()
        context.supersedeLayouts(on: [screens[0].id.storageKey])
        do {
            // Start Y, allow its join to freeze the request, then gate the first scan. X is already visible,
            // but its AX ID has not yet been delivered to the lifecycle monitor.
            try await Task.sleep(for: .milliseconds(350))
            fixture.state.withLock { $0.gateVisible = true }
            watchers.lifecycle.created(pid, windowID: 930_005, origin: context.capture())
            for _ in 0..<160 where !fixture.state.withLock({ $0.visibleStarted }) {
                try await Task.sleep(for: .milliseconds(10))
            }
            guard fixture.state.withLock({ $0.visibleStarted }) else { throw Failure.staleNewcomerPruningFailed }
            watchers.lifecycle.created(pid, windowID: nil, origin: context.capture())
            fixture.resumeVisible.signal()
            // Let the first attempt finish before the old callback completes. Y can move on B.
            for _ in 0..<80 where fixture.read(group[5].window) == CoordinateSpace.toAX(frames[5], primaryHeight: 1000) {
                try await Task.sleep(for: .milliseconds(10))
            }
            watchers.lifecycle.created(pid, windowID: 930_004, origin: early)
        }
        let landed = fixture.visible()
        guard (0..<2).allSatisfy({ index in
            landed.contains { $0.window == group[index].window && $0.frame == frames[index] }
        }),
              landed.contains(where: { $0.window == group[4].window && $0.frame == frames[4] }),
              landed.contains(where: { $0.window == group[5].window && $0.frame != frames[5] }) else {
            throw Failure.staleNewcomerPruningFailed
        }
        print("PASS: A newer explicit join moves only its announced window even while an older ID is unresolved")

        watchers.stop()
        // A launch can discover its document before an AX observer registers. A later AX callback for a
        // panel must keep the original launch scope, even though that panel does not appear in the tile scan.
        fixture.state.withLock { state in
            state.visible = [group[2].window, group[3].window, group[5].window]
            for index in [2, 3, 5] {
                state.frames[group[index].window.windowID!] = CoordinateSpace.toAX(frames[index], primaryHeight: 1000)
            }
        }
        watchers.watch(Array(group[2..<4]), display: screens[1])
        watchers.joinSoon(pid: pid, launched: true)
        watchers.lifecycle.created(pid, windowID: 930_009, origin: context.capture())
        for _ in 0..<150 where fixture.read(group[5].window) == CoordinateSpace.toAX(frames[5], primaryHeight: 1000) {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard fixture.visible().contains(where: { $0.window == group[5].window && $0.frame != frames[5] }) else {
            throw Failure.staleNewcomerPruningFailed
        }
        print("PASS: A later AX notification preserves a true launch's discovery of its first window")
    }

    private enum Failure: Error {
        case membershipLostBeforeTermination, pairNotRecovered, staleCallbackClosedNewGroup, staleReadClosedNewGroup
        case delayedDisappearanceLost, transientReadLost, cancelledRecoveryMoved
        case staleListReplacedNewGroup, unconfirmedMemberFilled
        case staleSettingsMoved
        case staleClosePolicySkipped, disabledMinimiseMoved
        case earlyTerminationContextLost
        case exclusionRetainedOldMember, excludedQuitMoved
        case consecutiveMinimiseLostSlot, staleNewcomerPruningFailed, passiveReconcile, startupLoginSync
    }
}
