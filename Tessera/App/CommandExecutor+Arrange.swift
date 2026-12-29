import AppKit
import TesseraCore

/// Moves the windows of a named layout or a remembered desk as one group, with one undo step.
extension CommandExecutor {
    struct Arrangement {
        var plan: ArrangePlan
        /// When a remembered desk is from, and its `SavedDesk.id`.
        var from: String?
        var restored: String?
        var oldest: ArrangeReport.Oldest?
    }

    /// What moving the windows came to. Every window is counted once.
    private struct Moved {
        var count = 0
        var constrained = 0
        /// Refused by their app, or moved by hand first.
        var skips: [PlaceSkip] = []
        var marker: Int?
        /// Where every window that was read stands now.
        var frames: [CGRect] = []
    }

    func arrange(_ subject: ArrangeReport.Subject, source: CommandSource,
                 plan makePlan: (DeskRead) async throws(Failure) -> Arrangement) async throws(Failure) -> CommandResult {
        try await arranging(.arrange(subject), on: displays.displays.inUse, source: source) { () async throws(Failure) in
            let desk: DeskRead, arrangement: Arrangement, moves = windows.moves.value
            do throws(Failure) {
                desk = try await readDesk()
                arrangement = try await makePlan(desk)
            } catch {
                // Undo has already spoken for this command, whatever else went wrong while it was reading.
                throw tileScan?.calledOff == true ? Self.tileUndone : error
            }
            guard tileScan?.calledOff != true else { throw Self.tileUndone }
            tileScan = nil
            let plan = arrangement.plan
            var report = ArrangeReport(subject: subject, moved: 0, settled: plan.settled.count, skips: plan.skips, away: plan.away,
                                       from: arrangement.from, oldest: arrangement.oldest)
            let last = model.restoredDesk(windows.moves, seeing: desk.open)
            guard !plan.moves.isEmpty else {
                try beginChanges()
                return finish(report, marker: nil, note: "", source: source)
            }
            let original = WindowMutationScope.ticket ?? windows.mutationContext.capture()
            // Where the windows go, and where they leave.
            let touched = Set(plan.moves.map(\.display)).union(plan.moves.compactMap { displayKey(of: desk.open[$0.window].frame) })
            try beginChanges()
            let before = touched.sorted().map { splitWatcher.snapshotWorkspace($0, ticket: original) }
            guard let display = displays.displays.first(where: { touched.contains($0.id.storageKey) }) else {
                throw Failure(message: WindowService.changedMessage)
            }
            guard let ticket = windows.mutationContext.overridingLayouts(original, on: touched) else {
                throw failure(original, on: display, reason: WindowService.changedMessage)
            }
            splitWatcher.explicitLayout(on: touched, ticket: ticket)
            let result: Moved
            do {
                result = try await WindowMutationScope.$ticket.withValue(ticket) {
                    try await move(plan.moves, of: desk, before: before, display: display, ticket: ticket)
                }
            } catch let error as Failure { throw error } catch { throw Failure(message: "Interrupted; try again") }
            // The next press goes further back, unless a window refused: then this desk gets one more try. A window moved by
            // hand starts it again.
            if let restored = arrangement.restored {
                let refused = result.skips.contains { if case .refused = $0 { true } else { false } }
                report.triesAgain = refused && !(last?.id == restored && last?.triesAgain == true)
                var left: [OpenWindow.Identity: [CGRect]] = [:]
                for index in plan.settled { desk.open[index].identity.map { left[$0] = [result.frames[index]] } }
                for move in plan.moves { desk.open[move.window].identity.map { left[$0] = [result.frames[move.window], move.goal] } }
                model.restoredDesk = result.skips.contains { if case .held = $0 { true } else { false } } ? nil
                    : RestoredDesk(id: restored, triesAgain: report.triesAgain, moves: moves, left: left)
            }
            report.moved = result.count
            report.skips += result.skips
            let note = result.constrained == 0 ? ""
                : " · \(result.constrained) kept \(result.constrained == 1 ? "its" : "their") own size"
            let spaces = ticket.workspaces.filter { touched.contains($0.key) }
            return finish(report, marker: result.marker, spaces: spaces, note: note, source: source)
        }
    }

    /// Moves the windows as one group. A window that refuses its place, or that the person has moved since it was read,
    /// stays where it is and the others still go: unlike a Tile, no window here depends on its neighbours.
    private func move(_ moves: [ArrangePlan.Move], of desk: DeskRead, before: [WorkspaceSnapshot], display: DisplayContext,
                      ticket: WindowMutationContext.Ticket) async throws(Failure) -> Moved {
        let touched = Set(before.map(\.key.display))
        splitWatcher.beginOwnMove()
        defer { splitWatcher.endOwnMove() }
        let group = moves.map { (window: desk.windows[$0.window].window, from: desk.windows[$0.window].frame, goal: $0.goal) }
        let (result, sent) = try await moveUntouched(group, ticket: ticket)
        if result.undone { throw Self.tileUndone }

        var moved = Moved(marker: result.undoMarker)
        var frames = desk.windows.map(\.frame), changed = Set<String>()
        for (index, entry) in group.enumerated() {
            let position = sent.firstIndex(of: index)
            let landed = position.flatMap { result.landed[$0] }
            let app = entry.window.bundleID ?? ""
            let now: CGRect? = if let landed { landed } else { await windows.frame(of: entry.window) }
            let hasMoved = now.map { !WindowService.near($0, entry.from) } ?? false
            frames[moves[index].window] = now ?? entry.from
            if position.map(result.overtaken.contains) ?? true {
                moved.skips.append(.held(app))
                continue
            }
            if hasMoved { changed.formUnion([entry.from, now ?? entry.from].compactMap(displayKey)) }
            guard let landed, hasMoved else {
                moved.skips.append(.refused(app))
                continue
            }
            moved.count += 1
            if !WindowPlace.matches(landed, entry.goal) { moved.constrained += 1 }
        }
        moved.frames = frames
        // Only a display that has a window somewhere else now lets its group go.
        let left = before.filter { changed.contains($0.key.display) }
        let learning = left.map { _ in LearningEdits() }
        func changes(watching: Bool) -> [WorkspaceChange] {
            zip(left, learning).map { snapshot, learning in
                let members = watching ? splitWatcher.workspaceStore[snapshot.key]?.group.map(\.window) ?? [] : []
                return splitWatcher.change(since: snapshot, members: members, learning: learning)
            }
        }
        splitWatcher.resumeInterrupted(before.filter { !changed.contains($0.key.display) }, ticket: ticket)
        guard windows.mutationContext.isCurrent(ticket, on: touched, refreshSpaces: true) else {
            // The Space these groups were on may no longer be the one showing, so they are named exactly.
            for snapshot in left { splitWatcher.workspaceStore.remove(snapshot.key) }
            if let batch = result.batch, await !keep(changes(watching: false), with: batch) { throw Self.tileUndone }
            throw failure(ticket, on: display, reason: "Display or Space changed before every window was moved")
        }
        for (snapshot, learning) in zip(left, learning) {
            splitWatcher.relinquish(snapshot.key.display, windows: group.map(\.window), recording: learning)
        }
        for (snapshot, learning) in zip(left, learning) {
            splitWatcher.recordLearning(on: snapshot.key.display, in: learning) {
                watchArrangement(desk, frames: frames, on: snapshot.key.display)
            }
        }
        if let batch = result.batch, await !keep(changes(watching: true), with: batch) { throw Self.tileUndone }
        return moved
    }

    /// Sends every window still where it was read, waiting first for a held mouse button. `sent` holds their indices.
    private func moveUntouched(_ group: [(window: WindowRef, from: CGRect, goal: CGRect)], ticket: WindowMutationContext.Ticket)
        async throws(Failure) -> (result: GroupMoveResult, sent: [Int]) {
        let pause = HandPause(mouseDown: splitWatcher.mouseDown, stopsAtHandMove: false)
        for _ in 0..<5 {
            var sent: [Int] = []
            for (index, entry) in group.enumerated() {
                let now = await windows.frame(of: entry.window)
                if now.map({ WindowService.near($0, entry.from) }) ?? true { sent.append(index) }
            }
            let result = await WindowMutationScope.$handPause.withValue(pause) {
                await windows.moveTogetherDetailed(sent.map { (group[$0].window, group[$0].goal) },
                                                   primaryHeight: ticket.topology.primaryHeight, duration: model.glideSeconds,
                                                   expectedFrames: sent.map { group[$0].from })
            }
            if result.outcome != .preflightRefused { return (result, sent) }
            if pause.gaveUp { throw Failure(message: "Let go of the mouse button and try again") }
            // One was moved while Tessera waited for the button, or something else is still moving it.
            do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
        }
        throw Failure(message: "Windows are still moving; try again")
    }

    /// Automatic tiling takes the display as it now stands, without learning it: an arrangement brought back isn't an
    /// adjustment. Windows that aren't side by side are left to the re-arm that follows every move.
    private func watchArrangement(_ desk: DeskRead, frames: [CGRect], on key: String) {
        guard let display = displays.displays.first(where: { $0.id.storageKey == key }) else { return }
        let excluded = model.settings.tilingExcludedBundleIDs
        let group: ManagedWindowGroup = zip(desk.windows, frames).compactMap { entry, frame in
            guard !excluded.contains(entry.window.bundleID ?? ""), displayKey(of: frame) == key else { return nil }
            return (entry.window, frame)
        }
        guard group.count > 1, case .success = SplitLearner.learn(
            group.map { ($0.window.bundleID, $0.frame) },
            usable: GridGeometry.usableFrame(display.visibleFrame, profile: display.profile), gap: display.profile.gap) else { return }
        splitWatcher.watch(group, display: display)
    }

    private func displayKey(of frame: CGRect) -> String? {
        DisplayResolver.display(containing: frame, in: displays.displays)?.id.storageKey
    }

    private func finish(_ report: ArrangeReport, marker: Int?, spaces: [String: UInt64] = [:], note: String,
                        source: CommandSource) -> CommandResult {
        let name = { (bundleID: String) in ExcludedAppsPane.name(for: bundleID) }
        if let display = displays.displays.inUse {
            var event = HelpEvent.windowless(.arranged(report, reasons: report.reasons(appName: name)), source: source, display: display)
            event.undoMarker = marker
            event.spaces = spaces
            onEvent?(event)
        }
        let done = report.placed > 0 || report.oldest != nil || report.skips.isEmpty
        return CommandResult(ok: done, message: report.message(appName: name) + note)
    }

    // MARK: - What a command placed

    /// Tells Restore My Desk which windows `body` has put somewhere, and where: that is where the person wants them. Redo
    /// counts and Undo doesn't.
    func notingPlaced<Result: Sendable>(by command: Command? = nil, _ body: () async -> Result) async -> Result {
        if WindowMutationScope.placed != nil { return await body() }
        switch command {
        case .undo, .undoAndSkipAutoTile: return await body()
        default: break
        }
        let placed = PlacedWindows(isRestoring: command == .restoreDesk)
        let result = await WindowMutationScope.$placed.withValue(placed) { await body() }
        placed.finish()
        let windows = placed.windows
        if !windows.isEmpty { onPlaced?(windows) }
        return result
    }

    /// Whether every display the move touched is still showing the Space it was on.
    func spacesStillShow(_ event: HelpEvent) -> Bool {
        let now = windows.mutationContext.capture().workspaces
        let connected = Set(displays.displays.map(\.id.storageKey))
        return event.spaces.allSatisfy { connected.contains($0.key) && now[$0.key] == $0.value }
    }
}
