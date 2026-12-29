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

    enum RedoState {
        case ready
        /// There is a step, but a command newer than it still has windows to move.
        case busy
        case nothing
    }

    /// What the next Redo would do. Finding a window of its step moved by hand clears Redo, for its place is newer than what
    /// was undone. Windows of apps in `excluding` don't count. Only that step is read, off the lanes that windows are moved
    /// on, so an app that hangs holds up nothing else. Cancelling skips the reads still waiting.
    func redoState(excluding: Set<String> = []) async -> RedoState {
        guard let next = redo.next else { return .nothing }
        let moves = next.moves.map(\.move).filter { !($0.move.ref.bundleID.map(excluding.contains) ?? false) }
        guard !moves.isEmpty else { return .nothing }
        guard inFlight.isEmpty else { return .busy }
        // Undo or Redo is still moving windows, so where they stand says nothing yet.
        guard generations.isEmpty else { return .ready }
        guard !isMovingForANewCommand else { return .busy }
        let era = redo.era, displays = (WindowMutationScope.ticket ?? mutationContext.capture()).topology.recoveryDisplays
        let moved = await withTaskGroup(of: Bool.self) { group in
            for move in moves {
                group.addTask { [readFrame] in
                    let window = move.move.ref
                    // No answer: closed or stuck, which the Redo itself finds out.
                    return await Self.previewRead(on: PreviewReadLane.queue(for: window.pid)) {
                        AXUIElementSetMessagingTimeout(window.element, Self.timeout)
                        return readFrame(window)
                    }.map { move.hasLeft(for: $0, displays: displays) } ?? false
                }
            }
            for await hasMoved in group where hasMoved {
                group.cancelAll()
                return true
            }
            return false
        }
        guard redo.era == era else { return .nothing }
        // An Undo or Redo has run meanwhile, and left the windows where it says.
        guard moved, generations.isEmpty, redo.next?.id == next.id else { return .ready }
        redo.clear()
        return .nothing
    }

    /// A command newer than anything undone has windows still to move.
    private var isMovingForANewCommand: Bool {
        !inFlight.isEmpty || batchOrders.keys.contains { !cancelledBatches.contains($0) }
    }

    /// Puts back the step Undo took last, as a new step for Undo. Like Undo, it drops a step whose windows are all gone and
    /// tries the one before, and keeps windows that did not go for another try. Call it once `redoState` says so, one at a
    /// time with Undo. Nil when a newer command has begun since, and still has windows to move.
    func redoLast(excluding: Set<String>) async -> UndoResult? {
        guard !redo.isEmpty else { return UndoResult(outcome: .nothing) }
        guard !isMovingForANewCommand else { return nil }
        let era = redo.era, batch = newBatch(), order = nextGeneration
        defer { mergeMoves(batch) }
        while let step = redo.pop() {
            guard var result = await restore(step.moves.map(\.move.move), order: order, changes: step.changes, excluding: excluding,
                                             redoing: step) else { continue }
            // Someone moved one of its windows while the others were going back: that is newer than all of this.
            if result.movedByHand { redo.clear() }
            redo.push(result.kept.map { kept in
                let old = step.moves.first { $0.window == kept.move.key }?.move
                let standing = kept.standing.map { ($0, mutationContext.capture().topology.placement($0)) } ?? old?.standing
                return (kept.move.key, RedoMove(move: kept.move, standing: standing, neverLanded: old?.neverLanded ?? false))
            }, changes: result.changes == nil ? step.changes : nil, since: era)
            undo.reinstate(result.reversed.map(\.move), order: order, changes: nil, batch: batch)
            (result.reverseStep, result.redoOrder) = (batch, order)
            return result
        }
        return UndoResult(outcome: .nothing)
    }

    /// Keeps what the Undo of the command at `order` took away, unless something newer has been done since. `heading` is
    /// where the moves it stopped were going.
    func keepForRedo(_ result: UndoResult, order: Int, since era: Int, heading: [UndoKey: CGRect] = [:]) -> UndoResult {
        let isBack = result.reversed.contains { !Self.matches($0.move.frame, $0.standing.frame) }
        let isAway = result.kept.contains { kept in kept.standing.map { !Self.matches($0, kept.move.frame) } ?? true }
        var result = result, era = era
        // The move it stopped had begun to move windows, which clears whatever was undone before it.
        if !heading.isEmpty, isBack || isAway, era == redo.era {
            redo.clear()
            era = redo.era
        }
        // Everything was in place already: there is nothing to put back.
        guard undo.lastOrder <= order, result.changes != nil || isBack else { return result }
        let topology = mutationContext.capture().topology
        result.reverseStep = redo.push(result.reversed.map { reversed in
            var move = reversed.move
            let goal = heading[move.key]
            if let goal { (move.frame, move.placement) = (goal, topology.placement(goal)) }
            return (move.key, RedoMove(move: move, standing: reversed.standing, neverLanded: goal != nil))
        }, changes: nil, since: era)
        return result
    }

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
        let display = topology.displays.first { $0.key == destination }?.bounds ?? displayBounds(for: goal)
        let anchored = WindowRecovery.anchoredOrigin(goal: goal, size: actual.size, display: display)
        if anchored != actual.origin {
            move(CGRect(origin: anchored, size: actual.size))
            guard let moved = settled() else { return nil }
            actual = moved
        }
        return (actual, topology.key(containing: actual) == destination
            && isPlaced(actual, from: start, goal: goal, anchored: anchored, display: display))
    }
}
