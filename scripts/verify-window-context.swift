import AppKit
import os
import TesseraCore

private final class ContextFixture: Sendable {
    struct State {
        var topology = WindowTopology(primary: 1, displays: [
            .init(number: 1, key: "a", bounds: CGRect(x: 0, y: 0, width: 1000, height: 800)),
            .init(number: 2, key: "b", bounds: CGRect(x: 1000, y: 0, width: 600, height: 900))])
        var spaces: [String: UInt64]? = ["a": 11, "b": 21]
        var frame = CGRect(x: 0, y: 0, width: 500, height: 800)
        var writes: [CGWindowID] = []
        var changeBOnWrite = false
        var topologyReads = 0
        /// Stops the next write that has really moved the window (over the 2 pt Undo ignores) until `resume`.
        var holdsMovedWrite = false
        var isHolding = false
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    let resume = DispatchSemaphore(value: 0)
    func topology() -> WindowTopology {
        state.withLock { state in
            state.topologyReads += 1
            return state.topology
        }
    }
    func spaces() -> [String: UInt64]? { state.withLock { $0.spaces } }
    func read(_ window: WindowRef) -> CGRect? { state.withLock { $0.frame } }
    func write(_ frame: CGRect, _ window: WindowRef, _ crossing: Bool) -> Bool {
        let holds = state.withLock { state in
            let holds = state.holdsMovedWrite && !WindowService.matches(frame, state.frame)
            state.frame = frame
            state.writes.append(window.windowID!)
            if state.changeBOnWrite { state.spaces?["b"] = 22; state.changeBOnWrite = false }
            if holds { (state.holdsMovedWrite, state.isHolding) = (false, true) }
            return holds
        }
        if holds { resume.wait() }
        return true
    }
}

enum VerifyWindowContext {
    @MainActor static func run() async throws {
        try await verifyInvalidationDuringSampling()
        let fixture = ContextFixture()
        let context = WindowMutationContext(topology: fixture.topology, workspaces: fixture.spaces)
        let pid = ProcessInfo.processInfo.processIdentifier
        let window = WindowRef(element: AXUIElementCreateApplication(pid), pid: pid, windowID: 123580, bundleID: "test.context")
        let service = WindowService(readFrame: fixture.read, writeFrame: fixture.write, mutationContext: context)
        fixture.state.withLock { $0.holdsMovedWrite = true }
        let moving = Task { await service.apply(CGRect(x: 500, y: 0, width: 500, height: 800), to: window,
                                                 primaryHeight: 800, crossingDisplays: false, duration: 0.4) }
        for _ in 0..<400 {
            if fixture.state.withLock({ $0.isHolding }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(fixture.state.withLock { $0.isHolding }, "The controlled glide never moved the window")
        fixture.state.withLock { state in
            state.topology = WindowTopology(primary: 2, displays: [
                .init(number: 1, key: "a", bounds: CGRect(x: -1000, y: 0, width: 1000, height: 800)),
                .init(number: 2, key: "b", bounds: CGRect(x: 0, y: 0, width: 600, height: 900))])
        }
        context.invalidateTopology()
        let writesAtChange = fixture.state.withLock { $0.writes.count }
        fixture.resume.signal()
        let result = await moving.value
        // A synchronous AX request already in flight cannot be recalled; subsequent requests must stop.
        guard case .failed = result, fixture.state.withLock({ $0.writes.count }) <= writesAtChange + 1 else {
            throw Failure.staleGlideWrote
        }
        print("PASS: Display invalidation stops subsequent glide writes")
        let undone = await service.undoLast()
        guard undone.restored, fixture.read(window) == CGRect(x: -1000, y: 0, width: 500, height: 800) else {
            throw Failure.undoUsedWrongDisplay
        }
        print("PASS: Undo maps a partial move back to its source display after the global origin changes")

        let original = context.capture()
        fixture.state.withLock { $0.spaces?["b"] = 22 }
        context.invalidateTopology(spaceNotification: true)
        guard context.isCurrent(original, on: ["a"], refreshSpaces: true),
              !context.isCurrent(original, on: ["b"]) else { throw Failure.unrelatedSpaceInvalidated }
        let change = context.consumeChanges(spaceNotification: true)
        guard change.displays == ["a", "b"] || change.displays == ["b"] else { throw Failure.badChangeSet }
        // The first change also includes the unconsumed primary-display change above.
        let afterTopology = context.capture()
        fixture.state.withLock { $0.spaces?["b"] = 23 }
        let next = context.consumeChanges(spaceNotification: true)
        guard !next.topology, next.displays == ["b"], context.isCurrent(afterTopology, on: ["a"]) else {
            throw Failure.unrelatedSpaceInvalidated
        }
        print("PASS: A secondary Space change invalidates its work while preserving another display's token")

        let count = fixture.state.withLock { $0.writes.count }
        let stale = await WindowMutationScope.$ticket.withValue(afterTopology) {
            await service.apply(CGRect(x: 0, y: 0, width: 600, height: 800), to: window,
                                primaryHeight: 900, crossingDisplays: true)
        }
        guard case .failed = stale, fixture.state.withLock({ $0.writes.count }) == count else { throw Failure.staleProducerWrote }
        print("PASS: Work captured before a Space change cannot begin a late frame write")

        fixture.state.withLock { $0.spaces = nil }
        let unknown = context.capture()
        _ = context.consumeChanges(spaceNotification: true)
        guard !context.isCurrent(unknown, on: ["a"]) else { throw Failure.unknownSpaceAccepted }
        print("PASS: Missing Space SPI conservatively invalidates work on a real Space notification")

        let fullscreen = WindowService(readFrame: fixture.read, writeFrame: fixture.write, mutationContext: context,
                                       fullscreen: { _ in true })
        let before = fixture.state.withLock { $0.writes.count }
        let refused = await fullscreen.apply(.zero, to: window, primaryHeight: 900, crossingDisplays: false)
        let hasUndo = await fullscreen.undoLast()
        guard case .failed(let message) = refused, message == WindowService.fullScreenMessage, !hasUndo.restored,
              fixture.state.withLock({ $0.writes.count }) == before else { throw Failure.fullscreenMoved }
        print("PASS: Full-screen placement is refused before any write or Undo entry")

        let silent = WindowService(readFrame: fixture.read, writeFrame: fixture.write, mutationContext: context,
                                   fullscreen: { _ in nil })
        let unknownRefused = await silent.apply(.zero, to: window, primaryHeight: 900, crossingDisplays: false)
        let silentUndo = await silent.undoLast()
        guard unknownRefused == .failed(WindowService.unreadableMessage), !silentUndo.restored,
              fixture.state.withLock({ $0.writes.count }) == before else { throw Failure.fullscreenMoved }
        print("PASS: A window whose app doesn't say whether it is full screen is left alone")

        let batchFixture = ContextFixture()
        let batchContext = WindowMutationContext(topology: batchFixture.topology, workspaces: batchFixture.spaces)
        let batchService = WindowService(readFrame: batchFixture.read, writeFrame: batchFixture.write, mutationContext: batchContext)
        let second = WindowRef(element: window.element, pid: pid, windowID: 123581, bundleID: "test.context")
        let batchTicket = batchContext.capture()
        batchFixture.state.withLock { $0.spaces?["b"] = 22 }
        batchContext.invalidateTopology(spaceNotification: true)
        _ = await WindowMutationScope.$ticket.withValue(batchTicket) {
            await batchService.moveTogether([(window, CGRect(x: 0, y: 0, width: 500, height: 800)),
                                              (second, CGRect(x: 1000, y: 0, width: 600, height: 800))],
                                             primaryHeight: 800, duration: 0)
        }
        guard !batchFixture.state.withLock({ $0.writes.contains(second.windowID!) }) else { throw Failure.batchLostScope }
        print("PASS: Multi-window movement propagates its original workspace token to child tasks")

        // Space notifications must still invalidate movement tickets when `learnSplits` is off (and after toggling off).
        let spaceOffFixture = ContextFixture()
        spaceOffFixture.state.withLock { $0.spaces = nil }
        let spaceOffContext = WindowMutationContext(topology: spaceOffFixture.topology, workspaces: spaceOffFixture.spaces)
        let spaceOffService = WindowService(readFrame: spaceOffFixture.read, writeFrame: spaceOffFixture.write,
                                            mutationContext: spaceOffContext)
        let spaceOffModel = SettingsModel()
        spaceOffModel.settings.learnSplits = false
        let displayA = DisplayContext(
            id: DisplayID(vendor: 1, model: 1, serial: 1, uuid: nil),
            visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 800),
            range: ColumnRange(minCols: 2, maxCols: 4, defaultCols: 2, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 2, gap: 0, padding: 0))
        let spaceOffDisplays = DisplayService(settings: { spaceOffModel.settings }, displays: [displayA])
        let spaceOffWatchers = SplitWatchers(windows: spaceOffService, displays: spaceOffDisplays, model: spaceOffModel)
        defer { spaceOffWatchers.stop() }
        let offTicket = spaceOffContext.capture()
        guard spaceOffContext.isCurrent(offTicket, on: ["a"]) else { throw Failure.spaceNotificationMissedWhenLearnSplitsOff }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        for _ in 0..<20 where spaceOffContext.isCurrent(offTicket, on: ["a"]) {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard !spaceOffContext.isCurrent(offTicket, on: ["a"]),
              spaceOffWatchers.watchers.isEmpty, spaceOffWatchers.pendingArm == nil,
              spaceOffWatchers.reconciliation == nil else {
            throw Failure.spaceNotificationMissedWhenLearnSplitsOff
        }
        // Toggling `learnSplits` on then off (`stop()`) must retain the Space notification subscription.
        spaceOffModel.settings.learnSplits = true
        spaceOffWatchers.configurationChanged(spaceOffModel.settings)
        spaceOffModel.settings.learnSplits = false
        spaceOffWatchers.configurationChanged(spaceOffModel.settings)
        let afterToggleOff = spaceOffContext.capture()
        guard spaceOffContext.isCurrent(afterToggleOff, on: ["a"]) else { throw Failure.spaceNotificationMissedWhenLearnSplitsOff }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        for _ in 0..<20 where spaceOffContext.isCurrent(afterToggleOff, on: ["a"]) {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard !spaceOffContext.isCurrent(afterToggleOff, on: ["a"]),
              spaceOffWatchers.pendingArm == nil else {
            throw Failure.spaceNotificationMissedWhenLearnSplitsOff
        }
        print("PASS: Space notification invalidates movement tickets even when learnSplits is disabled")
    }

    @MainActor private static func verifyInvalidationDuringSampling() async throws {
        let fixture = ContextFixture()
        let entered = OSAllocatedUnfairLock(initialState: false)
        let pauseReader = OSAllocatedUnfairLock(initialState: false)
        let released = DispatchSemaphore(value: 0)
        let readTopology: @Sendable () -> WindowTopology = {
            let value = fixture.topology()
            if pauseReader.withLock({ $0 }) {
                entered.withLock { $0 = true }
                _ = released.wait(timeout: .now() + 3)
            }
            return value
        }
        let context = WindowMutationContext(topology: readTopology, workspaces: fixture.spaces, fallbackInterval: .seconds(30))
        let ticket = context.capture()
        let before = fixture.state.withLock { $0.topologyReads }
        for _ in 0..<100 {
            precondition(context.isCurrent(ticket, on: ["b"], refreshSpaces: true))
        }
        precondition(fixture.state.withLock { $0.topologyReads } == before)
        print("PASS: 100 cached ticket validations requested zero additional topology samples")

        pauseReader.withLock { $0 = true }
        context.invalidateTopology()
        let sample = Task.detached { context.capture() }
        for _ in 0..<200 where !entered.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        precondition(entered.withLock { $0 }, "The isolated sampler did not start")
        let began = ContinuousClock.now
        let during = context.capture()
        precondition(!context.isCurrent(during, on: ["a"], refreshSpaces: true))
        precondition(context.overridingLayouts(during, on: ["a"]) == nil)
        precondition(context.acceptingLayoutChange(during, on: ["a"]) == nil)
        precondition(ContinuousClock.now - began < .seconds(1), "Main actor waited on the held sampler")
        fixture.state.withLock { $0.spaces?["b"] = 22 }
        let model = SettingsModel()
        model.settings.learnSplits = false
        let windows = WindowService(readFrame: fixture.read, writeFrame: fixture.write, mutationContext: context)
        let displays = DisplayService(settings: { model.settings }, displays: [])
        let watchers = SplitWatchers(windows: windows, displays: displays, model: model)
        var spaceChanges = 0
        watchers.onSpaceChange = { spaceChanges += 1 }
        watchers.contextsChanged(spaceNotification: true)
        let retry = watchers.pendingContextRefresh
        precondition(retry != nil && watchers.pendingContextSpaceChange)
        precondition(!context.isCurrent(ticket, on: ["b"]))
        watchers.stop()
        pauseReader.withLock { $0 = false }
        released.signal()
        _ = await sample.value
        _ = await retry?.value
        precondition(retry?.isCancelled == true && watchers.pendingContextRefresh == nil
            && !watchers.pendingContextSpaceChange && spaceChanges == 0)
        print("PASS: Stopping split watchers cancels a queued Space refresh")
        let change = context.consumeChanges(spaceNotification: false)
        precondition(change.ready && change.displays == ["b"])
        precondition(context.isCurrent(ticket, on: ["a"]) && !context.isCurrent(ticket, on: ["b"]))
        print("PASS: A Space event during sampling survives the old result and invalidates only the affected display")

        let routine = WindowMutationContext(topology: readTopology, workspaces: fixture.spaces, fallbackInterval: .zero)
        let current = routine.capture()
        entered.withLock { $0 = false }
        pauseReader.withLock { $0 = true }
        let background = Task.detached { routine.capture() }
        for _ in 0..<200 where !entered.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        precondition(entered.withLock { $0 })
        let validation = ContinuousClock.now
        precondition(routine.isCurrent(current, on: ["a", "b"], refreshSpaces: true))
        precondition(ContinuousClock.now - validation < .seconds(1), "Main actor waited for a routine sample")
        pauseReader.withLock { $0 = false }
        released.signal()
        _ = await background.value
        print("PASS: A routine sample leaves existing tickets usable until an actual change")

        let fallback = WindowMutationContext(topology: fixture.topology, workspaces: fixture.spaces,
                                             fallbackInterval: .milliseconds(20))
        let old = fallback.capture()
        fixture.state.withLock { $0.spaces?["a"] = 12 }
        try await Task.sleep(for: .milliseconds(30))
        precondition(!fallback.isCurrent(old, on: ["a"], refreshSpaces: true))
        precondition(fallback.isCurrent(old, on: ["b"]))
        print("PASS: The on-demand fallback detects a missed Space notification on its next due check")

        fixture.state.withLock { $0.spaces = nil }
        _ = fallback.consumeChanges(spaceNotification: true)
        let afterSwitch = fallback.capture()
        precondition(afterSwitch.workspaces.isEmpty)
        fixture.state.withLock { $0.spaces = ["a": 14, "b": 22] }
        fallback.invalidateTopology()
        precondition(fallback.capture().workspaces["a"] == 14)
        precondition(fallback.isCurrent(afterSwitch, on: ["a", "b"]))
        print("PASS: Recovering unreadable Space IDs does not cancel work twice")
    }

    private enum Failure: Error {
        case staleGlideWrote, undoUsedWrongDisplay, unrelatedSpaceInvalidated, badChangeSet, staleProducerWrote
        case unknownSpaceAccepted, fullscreenMoved, batchLostScope, spaceNotificationMissedWhenLearnSplitsOff
    }
}
