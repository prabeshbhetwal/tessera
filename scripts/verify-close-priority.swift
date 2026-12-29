import AppKit
import os
import TesseraCore

final class ClosePriorityFixture: Sendable {
    struct State {
        var frames: [CGWindowID: CGRect]
        var frontToBack: [WindowRef]
        var removed: [CGWindowID: Bool] = [:]
        var writes: Set<CGWindowID> = []
        var minimumWidths: [CGWindowID: CGFloat]
        var maximumWidth: CGFloat = .infinity
    }

    let windows: [WindowRef]
    let usable: CGRect
    let state: OSAllocatedUnfairLock<State>
    static let usable = CGRect(x: 0, y: 0, width: 3840, height: 1000)

    init(_ slots: [(String, CGRect)], frontToBack: [Int], minimumWidths: [Int: CGFloat] = [:], usable: CGRect = ClosePriorityFixture.usable,
         sharesApp: Bool = false) {
        self.usable = usable
        let windows = slots.enumerated().map { index, slot in
            let pid = pid_t(981_000 + index)
            return WindowRef(element: AXUIElementCreateApplication(pid), pid: sharesApp ? 981_000 : pid,
                             windowID: CGWindowID(380_000 + index), bundleID: slot.0)
        }
        self.windows = windows
        state = OSAllocatedUnfairLock(initialState: State(frames: Dictionary(uniqueKeysWithValues: zip(windows, slots).map {
            ($0.windowID!, CoordinateSpace.toAX($1.1, primaryHeight: usable.height))
        }), frontToBack: frontToBack.map { windows[$0] }, minimumWidths: Dictionary(uniqueKeysWithValues: minimumWidths.map {
            (windows[$0.key].windowID!, $0.value)
        })))
    }

    /// Nil for a window that isn't the fixture's: a Tile also asks about the real frontmost window, and that can have no
    /// window ID (Finder's desktop).
    func read(_ window: WindowRef) -> CGRect? { window.windowID.flatMap { id in state.withLock { $0.frames[id] } } }
    func removal(_ window: WindowRef) -> Bool? { state.withLock { $0.removed[window.windowID!] } }

    func write(_ frame: CGRect, _ window: WindowRef, _ crossing: Bool) -> Bool {
        state.withLock { state in
            let id = window.windowID!
            var actual = frame
            actual.size.width = min(state.maximumWidth, max(frame.width, state.minimumWidths[id, default: 0]))
            state.frames[id] = actual
            state.writes.insert(id)
        }
        return true
    }

    func windowServerRows() -> [[String: Any]] {
        let windows = state.withLock { state in state.frontToBack.compactMap { window in
            state.frames[window.windowID!].map { (window, $0) }
        } }
        return windows.compactMap { window, frame in
            guard let id = window.windowID else { return nil }
            return [kCGWindowLayer as String: 0, kCGWindowNumber as String: id, kCGWindowOwnerPID as String: window.pid,
                    kCGWindowBounds as String: frame.dictionaryRepresentation]
        }
    }

    /// The same with minimised windows, which are there but not on screen.
    func allWindowServerRows() -> [[String: Any]] {
        let away = state.withLock { state in windows.filter { state.removed[$0.windowID!] == true } }
        return windowServerRows().map { $0.merging([kCGWindowIsOnscreen as String: true]) { $1 } } + away.map {
            [kCGWindowLayer as String: 0, kCGWindowNumber as String: $0.windowID!, kCGWindowOwnerPID as String: $0.pid,
             kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 800, height: 600).dictionaryRepresentation]
        }
    }

    func visible(retaining: [WindowRef] = []) -> ManagedWindowGroup {
        let ordered = state.withLock { state in state.frontToBack.compactMap { window in
            state.frames[window.windowID!].map { (window, CoordinateSpace.fromAX($0, primaryHeight: usable.height)) }
        } }
        let indices = WindowVisibility.selectedIndices(ordered.map(\.1), resizable: ordered.map { _ in true },
                                                        forced: ordered.map { retaining.contains($0.0) })
        return indices.map { ordered[$0] }
    }

    /// The visible windows with their centre on `display`, as a scan of one display finds them.
    func visible(on display: CGRect, retaining: [WindowRef]) -> ManagedWindowGroup {
        visible(retaining: retaining).filter { display.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
    }

    func remove(_ index: Int, minimised: Bool = false) {
        let window = windows[index]
        state.withLock { state in
            state.frontToBack.removeAll { $0 == window }
            state.removed[window.windowID!] = minimised
        }
    }
}

enum VerifyClosePriority {
    private static let browser = "fixture.browser"
    private static let messages = "fixture.messages"
    private static let panel = "fixture.panel"
    private static let assistant = "fixture.assistant"
    private static let workbench = "fixture.workbench"

    @MainActor static func run() async throws {
        try await verifySequentialCloses()
        try await verifyCloseGaps()
        for exposure in PanelExposure.allCases { try await verifyPanelExposure(exposure) }
        print("PASS: A previously covered panel is left alone while the exact pair recovers")
        print("PASS: A newly visible or raised panel prevents unsafe recovery")
        try verifyJoinCohort()
    }

    @MainActor private static func verifySequentialCloses() async throws {
        let fixture = ClosePriorityFixture([
            (browser, rect(0, 768)), (messages, rect(768, 744)), (panel, rect(1512, 1024)),
            (assistant, rect(2536, 520)), (workbench, rect(3056, 784))
        ], frontToBack: [2, 1, 3, 4, 0], minimumWidths: [1: 744, 2: 1024])
        let (watchers, model, display) = setup(fixture)
        defer { watchers.stop() }
        let displayKey = display.id.storageKey
        let exactPair = split([browser, workbench], widths: [2284, 1556], updated: 1, display: displayKey)
        let equalSnapshots = (0..<5).map { index in
            split([browser, "fixture.equal-\(index)", "fixture.companion-a", "fixture.companion-b", workbench],
                  widths: [768, 768, 768, 768, 768], updated: Double(index + 2), display: displayKey)
        }
        let history = [exactPair] + equalSnapshots
        model.settings.learnedSplits = history
        watchers.watch(fixture.visible(), display: display)

        func depart(_ index: Int, minimised: Bool = false) {
            fixture.remove(index, minimised: minimised)
            let window = fixture.windows[index]
            let notification = minimised ? kAXWindowMiniaturizedNotification : kAXUIElementDestroyedNotification
            watchers.watchers[displayKey]?.handle(notification, element: window.element)
        }
        func recovered(_ count: Int, browserWidth: CGFloat) throws -> Bool {
            let after = fixture.visible().sorted { $0.frame.minX < $1.frame.minX }
            guard after.count == count, watchers.watchers[displayKey]?.watches(after) == true,
                  let first = after.first, first.window == fixture.windows[0], abs(first.frame.width - browserWidth) <= 1 else { return false }
            guard zip(after, after.dropFirst()).allSatisfy({ $0.frame.maxX <= $1.frame.minX + 1 }) else {
                throw Failure.overlappingRecovery
            }
            return true
        }

        depart(3)
        try await wait(for: .firstClose) { try recovered(4, browserWidth: 1288) }
        depart(1)
        try await wait(for: .secondClose) { try recovered(3, browserWidth: 2032) }
        depart(2, minimised: true)
        try await wait(for: .exactPair) {
            let after = fixture.visible().sorted { $0.frame.minX < $1.frame.minX }
            return after.map(\.window) == [fixture.windows[0], fixture.windows[4]]
                && zip(after.map(\.frame), [rect(0, 2284), rect(2284, 1556)]).allSatisfy { WindowService.matches($0, $1) }
        }
        // Restoring a split marks it as used; the splits themselves stay as they were.
        func undated(_ splits: [LearnedSplit]) -> [LearnedSplit] {
            splits.map { split in
                var split = split
                split.updated = .distantPast
                return split
            }.sorted { "\($0.key)" < "\($1.key)" }
        }
        guard undated(model.settings.learnedSplits) == undated(history) else { throw Failure.changedHistory }
        print("PASS: Legacy saved splits restore the browser through two closes, then restore the exact pair on minimise")
    }

    @MainActor private static func verifyPanelExposure(_ exposure: PanelExposure) async throws {
        let panelFrame = rect(900, 1000)
        let fixture = ClosePriorityFixture([
            (browser, rect(0, 1200)), (assistant, rect(1200, 1440)), (workbench, rect(2640, 1200)), (panel, panelFrame)
        ], frontToBack: exposure == .unseen ? [2, 1, 0] : [2, 1, 0, 3])
        let (watchers, model, display) = setup(fixture)
        defer { watchers.stop() }
        let displayKey = display.id.storageKey
        let background = fixture.windows[3]
        let initial = fixture.visible()
        guard !initial.contains(where: { $0.window == background }) else { throw Failure.invalidPanelFixture }
        model.settings.learnedSplits = [split([browser, workbench], widths: [2284, 1556], updated: 1, display: displayKey)]
        watchers.watch(initial, display: display)
        try await Task.sleep(for: SplitWatcher.settle + .milliseconds(50))
        watchers.rememberBackgroundWindows(fixture.windowServerRows())
        let workspace = watchers.workspaceKey(displayKey)
        let backgroundEvidence = watchers.workspaceStore[workspace]?.backgroundWindows[background.windowID!]
        guard (backgroundEvidence == nil) == (exposure == .unseen) else { throw Failure.invalidPanelFixture }

        fixture.remove(1)
        if exposure != .revealed {
            fixture.state.withLock { state in
                state.frontToBack.removeAll { $0 == background }
                state.frontToBack.insert(background, at: exposure == .raised ? 0 : state.frontToBack.count)
            }
        }
        guard fixture.visible().contains(where: { $0.window == background }) else { throw Failure.invalidPanelFixture }
        watchers.watchers[displayKey]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[1].element)
        guard watchers.pendingFills[displayKey] != nil else { throw Failure.invalidPanelFixture }

        if exposure == .revealed {
            try await wait(for: .revealedPanelBlocked) {
                let expected = [self.rect(0, 2284), self.rect(2284, 1556)]
                let frames = fixture.visible().sorted { $0.frame.minX < $1.frame.minX }
                return frames.map(\.window) == [fixture.windows[0], fixture.windows[2]]
                    && zip(frames.map(\.frame), expected).allSatisfy { WindowService.matches($0, $1) }
            }
            guard !fixture.state.withLock({ $0.writes.contains(background.windowID!) }),
                  fixture.read(background) == CoordinateSpace.toAX(panelFrame, primaryHeight: ClosePriorityFixture.usable.height) else {
                throw Failure.panelMoved
            }
        } else {
            try await wait(for: .unexpectedPanelRecovery) { watchers.pendingFills[displayKey] == nil }
            guard fixture.state.withLock({ $0.writes.isEmpty }) else { throw Failure.unexpectedPanelRecovery }
            guard watchers.workspaceStore[workspace]?.recoveryPending == false else { throw Failure.unwatchedSurvivors }
            // A window raised over the pair pauses its watch, as it does for any group; once it's behind them, the pair is
            // watched where it stands and the old vacancy stays as it is.
            fixture.state.withLock { state in
                state.frontToBack.removeAll { $0 == background }
                state.frontToBack.append(background)
            }
            watchers.armSoon(after: .zero)
            await watchers.pendingArm?.value
            let pair = fixture.visible().filter { $0.window != background }
            guard watchers.watchers[displayKey]?.watches(pair) == true,
                  fixture.state.withLock({ $0.writes.isEmpty }) else { throw Failure.unwatchedSurvivors }
        }
    }

    @MainActor private static func verifyJoinCohort() throws {
        let fixture = ClosePriorityFixture([
            (browser, rect(0, 1300)), (workbench, rect(1500, 1300)), (assistant, rect(2600, 1240)), (panel, rect(600, 1000))
        ], frontToBack: [2, 0, 1, 3])
        let cohort = Array(fixture.windows.prefix(3))
        let stacked = fixture.visible(retaining: cohort)
        let filtered = SplitWatchers.managedJoinWindows(in: stacked, cohort: cohort)
        guard let outsider = stacked.first(where: { $0.window == fixture.windows[3] }) else { throw Failure.invalidPanelFixture }
        let foreground = [outsider] + stacked.filter { $0.window != outsider.window }
        guard filtered?.map(\.window) == [cohort[2], cohort[0], cohort[1]],
              SplitWatchers.managedJoinWindows(in: foreground, cohort: cohort) == nil else { throw Failure.joinTiledPanel }
        print("PASS: Managed joins exclude an unrelated background panel and respect it if foreground")
    }

    @MainActor static func setup(_ fixture: ClosePriorityFixture) -> (SplitWatchers, SettingsModel, DisplayContext) {
        let model = SettingsModel()
        model.settings.snapSeconds = 0
        let display = DisplayContext(
            id: DisplayID(vendor: 71, model: 72, serial: 73, uuid: nil), visibleFrame: ClosePriorityFixture.usable,
            range: ColumnRange(minCols: 2, maxCols: 6, defaultCols: 5, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 5, gap: 0, padding: 0)
        )
        let key = display.id.storageKey
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [.init(number: 1, key: key, bounds: display.frame)])
        }, workspaces: { [key: 1] })
        let service = WindowService(readFrame: fixture.read, writeFrame: fixture.write,
                                    visibleWindows: { _, _, _, retaining in fixture.visible(retaining: retaining) },
                                    removalKind: fixture.removal, mutationContext: context)
        let displays = DisplayService(settings: { model.settings }, displays: [display])
        return (SplitWatchers(windows: service, displays: displays, model: model), model, display)
    }

    @MainActor static func wait(for failure: Failure, until condition: () throws -> Bool) async throws {
        for _ in 0..<80 {
            if try condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw failure
    }

    static func split(_ apps: [String], widths: [CGFloat], updated: Double, display: String) -> LearnedSplit {
        var x: CGFloat = 0
        let slots = zip(apps, widths).map { app, width in
            defer { x += width }
            return Slot(bundleID: app, rect: UnitRect(rect(x, width), in: ClosePriorityFixture.usable))
        }
        return LearnedSplit(key: SplitKey(display: display, bundleIDs: apps), slots: slots,
                            updated: Date(timeIntervalSinceReferenceDate: updated))
    }

    static func rect(_ x: CGFloat, _ width: CGFloat) -> CGRect {
        CGRect(x: x, y: 0, width: width, height: ClosePriorityFixture.usable.height)
    }

    private enum PanelExposure: CaseIterable { case revealed, raised, unseen }

    enum Failure: Error {
        case firstClose, secondClose, exactPair, changedHistory, overlappingRecovery, reservationLost, infeasibleRecovery
        case invalidPanelFixture, revealedPanelBlocked, unexpectedPanelRecovery, panelMoved, joinTiledPanel, unwatchedSurvivors
    }
}
