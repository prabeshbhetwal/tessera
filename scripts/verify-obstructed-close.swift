import AppKit
import os
import TesseraCore

/// Four full-height tiles on an ultrawide. The second leaves while a fifth window is showing.
@MainActor
enum VerifyObstructedClose {
    static func run() async throws {
        let checks = CheckList()
        await transientWindow(checks)
        await closeWhileCovered(checks)
        await movedSurvivor(checks)
        await newerCommand(checks)
        await interruptedRead(checks)
        await lastRetry(checks)
        await heldMouse(checks)
        await backgroundThroughSeam(checks)
        await knownBackgroundAndBlocker(checks)
        await handMoveAfterClearRead(checks)
        await anotherQuitDuringWait(checks)
        await lastWindowAfterObstruction(checks)
        await savedSizeWithLooseEdge(checks)
        await verifyRecoveryRetries(checks)
        await verifyReservedTiles(checks)
        await verifyVacancyIdentity(checks)
        try checks.finish()
    }

    @MainActor struct Row {
        let fixture: ClosePriorityFixture
        let watchers: SplitWatchers
        let display: DisplayContext
        let unread = OSAllocatedUnfairLock(initialState: [CGRect]())
        static let usable = CGRect(x: 0, y: 0, width: 3840, height: 1050)
        var key: String { display.id.storageKey }
        var origin: SplitWorkspaceStore.Key { watchers.workspaceKey(key) }
        var untouched: Bool { fixture.state.withLock { $0.writes.isEmpty } }
        var filled: Bool {
            let tiles = fixture.visible().filter { $0.window != fixture.windows[4] }.sorted { $0.frame.minX < $1.frame.minX }
            return tiles.map(\.window) == [0, 2, 3].map { fixture.windows[$0] }
                && tiles.first?.frame.minX == 0 && tiles.last?.frame.maxX == Self.usable.maxX
                && zip(tiles, tiles.dropFirst()).allSatisfy { abs($1.frame.minX - $0.frame.maxX - display.profile.gap) <= 1 }
                && !fixture.state.withLock { $0.writes.contains(fixture.windows[4].windowID!) }
        }

        init(gap: Double = 0, write: (@Sendable (ClosePriorityFixture, CGRect, WindowRef, Bool) -> Bool)? = nil,
             facts: WindowFacts = WindowFacts(), probe: SplitWatchers.ProcessProbe = .live) {
            let width = (Self.usable.width - gap * 3) / 4
            let tiles = (0..<4).map { index in
                ("tile.\(index)", CGRect(x: Double(index) * (width + gap), y: 0, width: width, height: Self.usable.height))
            }
            let panel = CGRect(x: gap == 0 ? 800 : 2500, y: 100, width: 800, height: 600)
            let behind = CGRect(x: 1500, y: 180, width: 800, height: 600)
            let fixture = ClosePriorityFixture(tiles + [("panel", panel), ("behind", behind)],
                                               frontToBack: [2, 0, 3, 1], usable: Self.usable)
            let model = SettingsModel()
            model.settings.snapSeconds = 0
            model.settings.learnSplits = true
            model.settings.splitFillsClosedGap = true
            model.settings.splitOnMinimise = .retile
            let display = DisplayContext(
                id: DisplayID(vendor: 91, model: 92, serial: 93, uuid: nil), visibleFrame: Self.usable,
                range: ColumnRange(minCols: 2, maxCols: 6, defaultCols: 5, maxRows: 2, isPortrait: false),
                profile: DisplayProfile(columns: 6, gap: gap, padding: 0))
            let key = display.id.storageKey
            let context = WindowMutationContext(topology: {
                WindowTopology(primary: 1, displays: [.init(number: 1, key: key, bounds: display.frame)])
            }, workspaces: { [key: 1] })
            let service = WindowService(readFrame: fixture.read, writeFrame: { frame, window, crossing in
                    write?(fixture, frame, window, crossing) ?? fixture.write(frame, window, crossing)
                },
                visibleWindows: { _, _, _, retained in fixture.visible(retaining: retained) },
                removalKind: fixture.removal, unreadWindows: { [unread] in unread.withLock { $0 } },
                windowRows: fixture.windowServerRows, facts: facts, mutationContext: context)
            let displays = DisplayService(settings: { model.settings }, displays: [display])
            self.fixture = fixture
            self.display = display
            watchers = SplitWatchers(windows: service, displays: displays, model: model, probe: probe)
            watchers.watch(fixture.visible(), display: display)
        }

        func panel(inFront: Bool) {
            let panel = fixture.windows[4]
            fixture.state.withLock { state in
                state.frontToBack.insert(panel, at: inFront ? 0 : state.frontToBack.count)
            }
        }

        func close(_ index: Int = 1) {
            fixture.remove(index)
            watchers.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[index].element)
        }

        func settle() async {
            await watchers.pendingFills[key]?.value
            await watchers.pendingArm?.value
        }

        func dismiss() async {
            fixture.remove(4)
            await watchers.readAndArm(display)
            await settle()
        }
    }

    private static func transientWindow(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        var events: [HelpEvent] = []
        row.watchers.onHelpEvent = { events.append($0) }
        row.panel(inFront: true)
        row.fixture.remove(1)
        row.watchers.applicationTerminated(row.fixture.windows[1].pid)
        await row.watchers.pendingResumes[row.key]?.value
        await row.settle()
        checks.expect(row.untouched, "A newly raised window keeps its place during a quit")
        checks.expect(events.first?.isNonEvent == true && events.first?.moment == nil,
                      "What Just Happened explains an obstruction without showing a tip")
        await row.dismiss()
        checks.expect(row.filled, "Dismissing the blocker lets the three unchanged survivors cover the missing quarter")
        let undo = await row.watchers.windows.undoLast()
        checks.expect(undo.restored && [0, 2, 3].allSatisfy { index in
            row.fixture.read(row.fixture.windows[index]) == CGRect(x: index * 960, y: 0, width: 960, height: 1050)
        },
                      "One Undo gives the surviving tiles their original quarters")
    }

    private static func closeWhileCovered(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        await row.watchers.watchers[row.key]?.baselineTask?.value
        row.panel(inFront: true)
        await row.watchers.readAndArm(row.display)
        row.close()
        await row.settle()
        checks.expect(row.untouched, "An overlapping window is never moved to make room")
        await row.dismiss()
        checks.expect(row.filled, "A close while another window covers the group is still accounted for")
    }

    private static func movedSurvivor(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        row.panel(inFront: true)
        row.close()
        await row.settle()
        row.fixture.state.withLock { $0.frames[row.fixture.windows[0].windowID!]?.size.width = 720 }
        await row.dismiss()
        checks.expect(row.untouched, "A hand change during the obstruction wins")
    }

    private static func newerCommand(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        row.panel(inFront: true)
        row.close()
        await row.settle()
        row.watchers.windows.mutationContext.supersedeLayouts(on: [row.key])
        await row.dismiss()
        checks.expect(row.untouched, "An explicit layout or Undo supersedes a blocked close")
    }

    private static func interruptedRead(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        let group = row.fixture.visible()
        let ticket = row.watchers.windows.mutationContext.capture()
        row.watchers.workspaceStore[row.origin]?.recoveryPending = true
        let partial = group.filter { $0.window != row.fixture.windows[1] && $0.window != row.fixture.windows[3] }
        let survivors = group.filter { $0.window != row.fixture.windows[1] }
        let first = row.watchers.survivorsMoved(partial, origin: row.origin, topology: ticket.topology)
        let second = row.watchers.survivorsMoved(survivors, origin: row.origin, topology: ticket.topology)
        var changed = survivors
        changed[changed.count - 1].frame.size.width -= 100
        let moved = row.watchers.survivorsMoved(changed, origin: row.origin, topology: ticket.topology)
        checks.expect(!first && !second && moved, "A survivor missing in the first read is compared with its last known frame")
    }

    private static func lastRetry(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        await row.watchers.watchers[row.key]?.baselineTask?.value
        row.watchers.workspaceStore[row.origin]?.recoveryPending = true
        row.watchers.workspaceStore[row.origin]?.recoveryRetries = SplitWatchers.recoveryRetryLimit
        await row.watchers.readAndArm(row.display)
        row.close()
        await row.settle()
        checks.expect(row.filled, "The next close still reaches the watcher after a previous recovery ran out of retries")
    }

    private static func heldMouse(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        row.watchers.mouseDown = { true }
        row.watchers.workspaceStore[row.origin]?.recoveryPending = true
        row.watchers.workspaceStore[row.origin]?.retryAfter = .now
        row.watchers.retryPendingRecoveries()
        checks.expect(row.watchers.workspaceStore[row.origin]?.recoveryRetries == 0,
                      "A held mouse button does not spend a delayed repair attempt")
    }

    private static func backgroundThroughSeam(_ checks: CheckList) async {
        let row = Row(gap: 8)
        defer { row.watchers.stop() }
        await row.watchers.watchers[row.key]?.baselineTask?.value
        row.panel(inFront: false)
        row.watchers.rememberBackgroundWindows(row.fixture.windowServerRows())
        row.close()
        await row.settle()
        checks.expect(row.filled, "A known background window showing only through a configured seam does not block the fill")
    }

    private static func knownBackgroundAndBlocker(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        await row.watchers.watchers[row.key]?.baselineTask?.value
        row.fixture.state.withLock { $0.frontToBack.append(row.fixture.windows[5]) }
        row.watchers.rememberBackgroundWindows(row.fixture.windowServerRows())
        row.panel(inFront: true)
        row.close()
        await row.settle()
        checks.expect(row.untouched, "A known background window does not excuse a second window in front")
        await row.dismiss()
        checks.expect(row.filled && !row.fixture.state.withLock { $0.writes.contains(row.fixture.windows[5].windowID!) },
                      "The transient blocker can leave while a previously covered window stays behind")
    }

    private static func handMoveAfterClearRead(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        row.panel(inFront: true)
        row.close()
        await row.settle()
        row.fixture.remove(4)
        let resumed = row.watchers.resumeIfClear(row.fixture.visible(), at: row.origin, completeRead: true)
        row.fixture.state.withLock { $0.frames[row.fixture.windows[0].windowID!]?.size.width = 750 }
        await row.settle()
        checks.expect(resumed && row.untouched, "A hand change after the clear read and before the next AX read still wins")
    }

    private static func anotherQuitDuringWait(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        row.panel(inFront: true)
        row.close()
        await row.settle()
        row.fixture.remove(2)
        row.watchers.applicationTerminated(row.fixture.windows[2].pid)
        await row.watchers.pendingResumes[row.key]?.value
        await row.settle()
        checks.expect(row.untouched, "Two departures still leave the blocker alone")
        await row.dismiss()
        let ends = row.fixture.visible().sorted { $0.frame.minX < $1.frame.minX }
        checks.expect(ends.count == 2 && ends[0].frame.maxX == ends[1].frame.minX,
                      "A second app quitting while blocked preserves the first vacancy")
    }

    private static func lastWindowAfterObstruction(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        let saved = CGRect(x: 960, y: 0, width: 1920, height: Row.usable.height)
        row.watchers.model.settings.learnedSplits = [LearnedSplit(
            key: SplitKey(display: row.key, bundleIDs: ["tile.0"]),
            slots: [Slot(bundleID: "tile.0", rect: UnitRect(saved, in: Row.usable))],
            updated: Date(), pinned: true)]
        var events: [HelpEvent] = []
        row.watchers.onHelpEvent = { events.append($0) }
        row.panel(inFront: true)
        row.fixture.remove(2)
        row.fixture.remove(3)
        row.close()
        await row.settle()
        checks.expect(row.untouched && row.watchers.workspaceStore[row.origin]?.obstructedClose != nil,
                      "A last window waits for the overlapping panel to leave")
        await row.dismiss()
        checks.expect(row.fixture.visible().first?.frame == saved,
                      "Delayed recovery honours a single window saved with Remember Split")
        checks.expect(events.last?.kind == .lastWindow(app: HelpEvent.appName(row.fixture.windows[0]), personalised: true),
                      "The last-window explanation recognises the saved preference after a delay")
    }

    private static func savedSizeWithLooseEdge(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        var split = VerifyClosePriority.split(["tile.3", "other"], widths: [930, 2910], updated: 1, display: row.key)
        split.recordResize(split.slots[0], usable: Row.usable)
        row.watchers.model.settings.learnedSplits = [split]
        row.fixture.state.withLock { $0.frames[row.fixture.windows[3].windowID!]?.size.width = 930 }
        row.watchers.watch(row.fixture.visible(), display: row.display)
        row.close()
        await row.settle()
        let frames = row.fixture.visible().map(\.frame)
        checks.expect(LearnedSplit.coverage(of: frames, in: Row.usable, gap: 0) >= SplitBalancer.fullCoverageThreshold,
                      "A size preference cannot leave a quarter open in a previously full row with a short outer edge")
    }
}
