import AppKit
import TesseraCore

/// ⌃⌥⇧Z: puts back what Undo took away. `WindowService+Restore.swift` writes the frames, as it does for Undo.
extension WindowService {
    struct RedoMove: Sendable {
        /// Sends the window where it was before Undo, or where it was still heading.
        let move: WindowUndoHistory.Move
        /// Where Undo left the window. Anywhere else, and someone has moved it since.
        let standing: RestingFrame.Value?
        /// Undo stopped the window on its way, so the app never said what size it takes there.
        let neverLanded: Bool

        /// Someone has moved the window since Undo left it, and `now` is where. macOS moving it along when displays are
        /// rearranged doesn't count.
        func hasLeft(for now: CGRect, displays: [WindowPlacementSnapshot.Display]) -> Bool {
            guard let standing else { return false }
            return !WindowService.matches(now, standing.frame) && !WindowService.matches(now, standing.placement.resolved(in: displays))
        }
    }
    typealias RedoSteps = RedoHistory<UndoKey, RedoMove, UndoStepChanges>
    /// The redo step holding the windows that didn't go with the undo step `batch`, `moves` as that Redo ended, and the
    /// windows it did move, with where it left them.
    typealias UnfinishedRedo = (step: Int, batch: Int, moves: Int, placed: [RedoMove])

    enum RedoState {
        case ready
        /// There is a step, but a command newer than it still has windows to move.
        case busy
        case nothing
    }

    /// What the next Redo would do. Finding a window of its step moved by hand clears Redo, for its place is newer than what
    /// was undone, and a step whose windows have all closed gives way to the one before it. Windows of apps in `excluding`
    /// don't count. Only that step is read, off the lanes that windows are moved on, so an app that hangs holds up nothing
    /// else. Cancelling skips the reads still waiting.
    func redoState(excluding: Set<String> = []) async -> RedoState {
        while let next = redo.next {
            let moves = next.moves.map(\.move).filter { !($0.move.ref.bundleID.map(excluding.contains) ?? false) }
            guard !moves.isEmpty else { return .nothing }
            guard inFlight.isEmpty else { return .busy }
            // Undo or Redo is still moving windows, so where they stand says nothing yet.
            guard generations.isEmpty else { return .ready }
            guard !isMovingForANewCommand else { return .busy }
            let era = redo.era, looks = await look(at: moves)
            guard redo.era == era else { return .nothing }
            guard !Task.isCancelled else { return .ready }
            // An Undo or Redo has run meanwhile, and left the windows where it says.
            guard generations.isEmpty, redo.next?.id == next.id else { continue }
            if looks.contains(.moved) {
                redo.clear()
                return .nothing
            }
            guard looks.allSatisfy({ $0 == .closed }) else { return .ready }
            // An excluded app's window holds its step, as it does for Undo.
            guard moves.count == next.moves.count else { return .nothing }
            _ = redo.pop()
        }
        return .nothing
    }

    private enum Look { case unmoved, moved, closed }

    /// Stops at the first window found moved.
    private func look(at moves: [RedoMove]) async -> [Look] {
        let displays = (WindowMutationScope.ticket ?? mutationContext.capture()).topology.recoveryDisplays
        return await withTaskGroup(of: Look.self) { group in
            for move in moves {
                group.addTask { [readFrame, windowRows, facts] in
                    let window = move.move.ref
                    return await Self.previewRead(on: PreviewReadLane.queue(for: window.pid)) {
                        AXUIElementSetMessagingTimeout(window.element, Self.timeout)
                        if Self.isPutAway(window, rows: windowRows, facts: facts) { return .closed }
                        if let now = readFrame(window) { return move.hasLeft(for: now, displays: displays) ? .moved : .unmoved }
                        // A stuck app doesn't answer either. The Redo itself finds that out.
                        let error: AXError = AX.isValid(window.element) ? .cannotComplete : .invalidUIElement
                        return Self.isGone(window, error: error) ? .closed : .unmoved
                    } ?? .unmoved
                }
            }
            var looks: [Look] = []
            for await look in group {
                looks.append(look)
                if look == .moved {
                    group.cancelAll()
                    break
                }
            }
            return looks
        }
    }

    /// A command newer than anything undone has windows still to move.
    private var isMovingForANewCommand: Bool {
        !inFlight.isEmpty || batchOrders.keys.contains { !cancelledBatches.contains($0) }
    }

    /// Puts back the step Undo took last, as a new step for Undo. Like Undo, it drops a step whose windows are all gone and
    /// tries the one before, and keeps windows that did not go for another try. Call it once `redoState` says so, one at a
    /// time with Undo. Nil when a newer command has begun since, and still has windows to move.
    func redoLast(excluding: Set<String>) async -> UndoResult? {
        while !redo.isEmpty {
            let stands = await unfinishedRedoStands()
            guard !isMovingForANewCommand else { return nil }
            if let result = await redoNext(excluding: excluding, finishing: stands) { return result }
            // The windows of the step before haven't been looked at yet.
            switch await redoState(excluding: excluding) {
            case .ready: continue
            case .busy: return nil
            case .nothing: return UndoResult(outcome: .nothing)
            }
        }
        return UndoResult(outcome: .nothing)
    }

    /// The windows an earlier press of the next step moved are still where it left them. `moves` doesn't count a drag while
    /// Tessera isn't remembering the desk.
    private func unfinishedRedoStands() async -> Bool {
        guard let unfinishedRedo, unfinishedRedo.step == redo.next?.id else { return false }
        return await !look(at: unfinishedRedo.placed).contains(.moved)
    }

    /// Nil when every window of the step is gone. `finishing` is `unfinishedRedoStands`.
    private func redoNext(excluding: Set<String>, finishing: Bool) async -> UndoResult? {
        guard let step = redo.pop() else { return nil }
        // The other windows of this step went on an earlier press, and nothing has moved since: one Undo takes back both.
        var begun: UnfinishedRedo?
        // No closure here: older Swift 6 compilers won't pass `step` on to `restore` once one has captured it.
        if finishing, let last = unfinishedRedo, last.step == step.id, last.moves == moves.value, undo.isLatest(batch: last.batch) {
            begun = last
        }
        let era = redo.era, batch = newBatch(), order = nextGeneration
        defer { mergeMoves(batch) }
        guard var result = await restore(step.moves.map(\.move.move), order: order, changes: step.changes, excluding: excluding,
                                         redoing: step) else { return nil }
        // Someone moved one of its windows while the others were going back: that is newer than all of this.
        if result.movedByHand { redo.clear() }
        let rest = redo.push(result.kept.map { kept in
            let old = step.moves.first { $0.window == kept.move.key }?.move
            let standing = kept.standing.map { ($0, mutationContext.capture().topology.placement($0)) } ?? old?.standing
            return (kept.move.key, RedoMove(move: kept.move, standing: standing, neverLanded: old?.neverLanded ?? false))
        }, changes: result.changes == nil ? step.changes : nil, since: era)
        undo.reinstate(result.reversed.map(\.move), order: order, changes: nil, batch: batch)
        if let begun { _ = joinBatch(batch, to: begun.batch) }
        let placed = result.reversed.map { RedoMove(move: $0.move, standing: $0.standing, neverLanded: false) }
        let earlier = (begun?.placed ?? []).filter { old in !placed.contains { $0.move.key == old.move.key } }
        unfinishedRedo = rest.map { ($0, begun?.batch ?? batch, moves.value, earlier + placed) }
        (result.reverseStep, result.redoOrder) = (begun?.batch ?? batch, order)
        return result
    }

    /// Keeps what the Undo of the command at `order` took away, unless something newer has been done since. `heading` is
    /// where the moves it stopped were going.
    func keepForRedo(_ result: UndoResult, order: Int, since era: Int, excluding: Set<String>, heading: [UndoKey: CGRect] = [:]) -> UndoResult {
        let isBack = result.reversed.contains { !Self.matches($0.move.frame, $0.standing.frame) }
        let isAway = result.kept.contains { kept in kept.standing.map { !Self.matches($0, kept.move.frame) } ?? true }
        var result = result, era = era
        // The move it stopped had begun to move windows, which clears whatever was undone before it.
        if !heading.isEmpty, isBack || isAway, era == redo.era {
            redo.clear()
            era = redo.era
        }
        // Everything was in place already: there is nothing to put back.
        guard undo.lastOrder(upTo: .max, excluding: excluding) <= order, result.changes != nil || isBack else { return result }
        let topology = mutationContext.capture().topology
        result.reverseStep = redo.push(result.reversed.map { reversed in
            var move = reversed.move
            let goal = heading[move.key]
            if let goal { (move.frame, move.placement) = (goal, topology.placement(goal)) }
            return (move.key, RedoMove(move: move, standing: reversed.standing, neverLanded: goal != nil))
        }, changes: nil, since: era)
        return result
    }

    func attachToRedone(_ changes: UndoStepChanges, batch: Int) { undo.add(changes, toBatch: batch) }
    func attachToRedo(_ changes: UndoStepChanges, step: Int) { redo.attach(changes, to: step) }

    /// Leaves a move that has really moved its window as an undo step. Nothing undone before it can be redone.
    @discardableResult
    func record(_ before: RestingFrame.Value, of window: WindowRef, batch: Int?, order: Int) -> Int? {
        redo.clear()
        return undo.push(before.frame, for: window, key: Self.key(for: window), batch: batch, order: order, placement: before.placement)
    }

    /// Finishes a move that Undo had stopped on its way, so the app never said what size it takes there: ends it where
    /// `apply` would have. Nil when the window can't be read, or didn't get there. Runs on the app's `FrameWriteLane`.
    static func finish(_ goal: CGRect, from start: CGRect, in topology: WindowTopology,
                       read: () -> CGRect?, move: (CGRect) -> Void) -> (actual: CGRect, isPlaced: Bool)? {
        // Some apps apply a frame a beat late.
        func settled() -> CGRect? {
            Thread.sleep(forTimeInterval: 0.04)
            return read().flatMap { AX.isUsableFrame($0) ? $0 : nil }
        }
        guard var actual = settled() else { return nil }
        if matches(actual, goal) { return (actual, true) }
        let destination = topology.key(containing: goal)
        let display = topology.displays.first { $0.key == destination }?.visibleBounds ?? displayBounds(for: goal)
        var anchored = WindowRecovery.anchoredOrigin(goal: goal, size: actual.size, display: display)
        if abs(anchored.x - actual.origin.x) > 1 || abs(anchored.y - actual.origin.y) > 1 {
            move(CGRect(origin: anchored, size: actual.size))
            guard let moved = settled() else { return nil }
            actual = moved
            anchored = WindowRecovery.anchoredOrigin(goal: goal, size: actual.size, display: display)
        }
        return (actual, topology.key(containing: actual) == destination
            && isPlaced(actual, from: start, goal: goal, anchored: anchored, display: display))
    }
}
