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
    }
    typealias RedoSteps = RedoHistory<UndoKey, RedoMove, UndoStepChanges>

    /// Whether the next Redo has something to put back. Finding a window moved by hand clears Redo, for its place is newer
    /// than what was undone. Windows of apps in `excluding` don't count.
    func canRedo(excluding: Set<String> = []) async -> Bool {
        guard let next = redo.next else { return false }
        // Undo or Redo is still moving windows, so where they stand says nothing yet. (Any other move has cleared Redo.)
        guard generations.isEmpty else { return true }
        guard !isMovingForANewCommand else { return false }
        let era = redo.era, displays = (WindowMutationScope.ticket ?? mutationContext.capture()).topology.recoveryDisplays
        let moves = redo.latestMoves.map(\.move).filter { !($0.move.ref.bundleID.map(excluding.contains) ?? false) }
        let moved = await withTaskGroup(of: Bool.self) { group in
            for move in moves {
                group.addTask { [readFrame] in
                    let window = move.move.ref
                    return await FrameWriteLane.run(for: window.pid) {
                        AXUIElementSetMessagingTimeout(window.element, Self.timeout)
                        // No answer: closed or stuck, which the Redo itself finds out.
                        guard let standing = move.standing, let now = readFrame(window) else { return false }
                        // macOS moves windows along when displays are rearranged.
                        return !Self.matches(now, standing.frame) && !Self.matches(now, standing.placement.resolved(in: displays))
                    }
                }
            }
            for await hasMoved in group where hasMoved { return true }
            return false
        }
        guard redo.era == era else { return false }
        // An Undo or Redo has run meanwhile, and left the windows where it says.
        guard moved, generations.isEmpty, redo.next?.id == next.id else { return true }
        redo.clear()
        return false
    }

    /// A command newer than anything undone has windows still to move.
    private var isMovingForANewCommand: Bool {
        !inFlight.isEmpty || batchOrders.keys.contains { !cancelledBatches.contains($0) }
    }

    /// Puts back the step Undo took last, as a new step for Undo. Like Undo, it drops a step whose windows are all gone and
    /// tries the one before, and keeps windows that did not go for another try. Call it once `canRedo` says so, one at a
    /// time with Undo.
    func redoLast(excluding: Set<String>) async -> UndoResult {
        guard !redo.isEmpty, !isMovingForANewCommand else { return UndoResult(outcome: .nothing) }
        let era = redo.era, batch = newBatch(), order = nextGeneration
        defer { mergeMoves(batch) }
        while let step = redo.pop() {
            guard var result = await restore(step.moves.map(\.move.move), order: order, changes: step.changes, excluding: excluding,
                                             redoing: step) else { continue }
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
        let isLatest = undo.lastOrder <= order && !isMovingForANewCommand
        // Everything was in place already: there is nothing to put back.
        guard isLatest, result.changes != nil || result.reversed.contains(where: { !Self.matches($0.move.frame, $0.standing.frame) })
        else { return result }
        var result = result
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

    /// Whether a window that didn't take its exact goal has still been redone: it had never landed there, so the size its
    /// app gives it now is the one the command would have ended with.
    static func settles(_ actual: CGRect, from leaving: CGRect?, for key: UndoKey, in step: RedoSteps.Step) -> Bool {
        guard step.moves.first(where: { $0.window == key })?.move.neverLanded == true, let leaving else { return false }
        return !matches(leaving, actual)
    }
}
