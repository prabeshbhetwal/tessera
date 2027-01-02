import AppKit
import TesseraCore

/// ⌃⌥Z. Kept apart from `WindowService.swift` for its line limit; `WindowService+Restore.swift` writes the frames.
extension WindowService {
    /// True when at least one completed or in-flight move is available to undo.
    var hasUndoSteps: Bool {
        hasUndoSteps(excluding: [])
    }

    func hasUndoSteps(excluding: Set<String>) -> Bool {
        undo.lastOrder(upTo: .max, excluding: excluding) >= 0 ||
            inFlight.values.contains { !($0.window.bundleID.map(excluding.contains) ?? false) }
    }

    /// Current latest undo marker when an undoable step exists and no newer move is in flight.
    var latestUndoMarker: Int? {
        let latestOrder = undo.lastOrder
        guard latestOrder >= 0, !hasUnfinishedMove(since: latestOrder) else { return nil }
        return undo.marker
    }

    /// Whether Undo would take back exactly the step a card remembers by `marker`.
    func canUndo(_ marker: Int?) -> Bool { marker != nil && latestUndoMarker == marker }

    /// Whether Undo, rather than a newer command, has taken `window` since `began`: nil when it hasn't, and false when it
    /// had nothing to put back.
    func undoTook(_ window: WindowRef, since began: Date) -> Bool? {
        undoReports.taken[Self.key(for: window)].flatMap { $0.at >= began ? $0.moved : nil }
    }

    private func hasUnfinishedMove(since order: Int) -> Bool {
        inFlight.values.contains { $0.order >= order } || batchOrders.values.contains { $0 >= order }
    }

    /// Undoes the most recent step: one move, or every window of a tile. A move still under way (gliding, or a Tile
    /// whose windows are still landing) counts as the most recent: it stops and goes back. Windows of apps in
    /// `excluding` (excluded after the move) are left alone. A step whose windows are all gone is dropped and the one
    /// before it tried; live windows that did not restore stay available for another Undo. A step held only
    /// by excluded apps stays available if the exclusion is lifted. Ordinary Undo skips it.
    ///
    /// Choosing the step and claiming its windows happens before the first suspension; the frames are then written off
    /// the actor. One at a time: `CommandExecutor.undoLast` queues them.
    func undoLast(excluding: Set<String> = [], expectedMarker: Int? = nil, expectedDisplay: String? = nil) async -> UndoOutcome {
        await undoLastWithFrames(excluding: excluding, expectedMarker: expectedMarker, expectedDisplay: expectedDisplay).outcome
    }

    /// The outcome, display frames and changes must belong to the same Undo. It never reaches a move started after
    /// `ceiling` (a `nextGeneration`), which is when this call began unless the caller says otherwise.
    func undoLastWithFrames(excluding: Set<String>, expectedMarker: Int?, expectedDisplay: String? = nil,
                            startedBy ceiling: Int? = nil) async -> UndoResult {
        let ceiling = ceiling ?? nextGeneration, era = redo.era
        if let expectedDisplay {
            guard let ticket = WindowMutationScope.ticket,
                  mutationContext.isCurrent(ticket, on: [expectedDisplay], refreshSpaces: true) else { return UndoResult(outcome: .nothing) }
        }
        if let expectedMarker {
            let previousOrder = undo.lastOrder
            guard undo.marker == expectedMarker, previousOrder >= 0,
                  !hasUnfinishedMove(since: previousOrder) else { return UndoResult(outcome: .nothing) }
        }
        if expectedMarker == nil, let unfinished = takeUnfinishedMoves(upTo: ceiling, excluding: excluding) {
            // Called off before any window moved: that was the latest command, so the step before it stays.
            guard !unfinished.moves.isEmpty else {
                return UndoResult(outcome: .restored, stoppedTile: unfinished.tile, stopped: unfinished.stopped)
            }
            if var result = await restore(unfinished.moves, order: unfinished.order, changes: nil, resting: unfinished.resting,
                                            excluding: excluding) {
                (result.stoppedTile, result.stopped) = (unfinished.tile, unfinished.stopped)
                return keepForRedo(result, order: unfinished.order, since: era, excluding: excluding, heading: unfinished.goals)
            }
            if expectedMarker != nil { return UndoResult(outcome: .nothing) }
        }
        while true {
            guard let step = undo.popStep(upTo: ceiling, excluding: excluding, requireLatest: expectedMarker != nil) else { break }
            if var result = await restore(step.moves, order: step.order, changes: step.changes, origins: step.origins, excluding: excluding) {
                result.undoneMarker = step.marker
                return keepForRedo(result, order: step.order, since: era, excluding: excluding)
            }
            if expectedMarker != nil { break }
        }
        return UndoResult(outcome: .nothing)
    }

    /// The latest command when it hasn't finished: a move still gliding, or a batch (a Tile) with moves still under way,
    /// not yet merged or not yet begun. Its moves stop and come back with what the batch already landed; the batch is
    /// cancelled so nothing more of it lands. Nil when the latest command is finished, so Undo pops the latest step.
    private func takeUnfinishedMoves(upTo ceiling: Int, excluding: Set<String>)
        -> (moves: [WindowUndoHistory.Move], order: Int, resting: [UndoKey: RestingFrame], goals: [UndoKey: CGRect], tile: String?, stopped: [WindowRef])? {
        let latestInFlight = inFlight.values.filter {
            $0.order <= ceiling && !($0.window.bundleID.map(excluding.contains) ?? false)
        }.max { $0.order < $1.order }
        let latestBatch = batchOrders.filter { $0.value <= ceiling && !cancelledBatches.contains($0.key) }.max { $0.value < $1.value }
        let finished = undo.lastOrder(upTo: ceiling, excluding: excluding)
        let batch: Int?
        let order: Int
        if let latestInFlight, latestInFlight.order >= max(finished, latestBatch?.value ?? 0) {
            (batch, order) = (latestInFlight.batch, latestInFlight.order)
        } else if let latestBatch, latestBatch.value >= finished {
            (batch, order) = (latestBatch.key, latestBatch.value)
        } else {
            return nil
        }
        if let batch {
            cancelledBatches.insert(batch)
            pendingGroupCommits[batch]?.commit.invalidate()
        }
        // Landed moves first: a window moved twice in its batch goes back to where it began.
        var moves = batch.map { undo.takeBatch($0) } ?? []
        let stopping = inFlight.filter { batch != nil ? $0.value.batch == batch : $0.value.order == order }
        let inOrder = stopping.sorted { $0.value.generation < $1.value.generation }
        for (key, move) in inOrder {
            // Nil only while the move waits for its first look at the window: it has written nothing to put back.
            if let before = move.resting.value { moves.append((key, move.window, before.frame, before.placement)) }
            // Dropping its generation makes its glide or re-check stop (see `glide` and `apply`).
            writePermits.removeValue(forKey: key)?.revoke()
            generations[key] = nil
            glideStart[key] = nil
            inFlight[key] = nil
        }
        for key in stopping.keys { undoReports.taken[key] = (Date(), !moves.isEmpty) }
        if let batch { undoReports.stopped[batch] = !moves.isEmpty }
        var seen = Set<UndoKey>()
        return (moves.filter { seen.insert($0.key).inserted }, order, stopping.mapValues(\.resting), stopping.mapValues(\.goal),
                batch.flatMap { undoReports.tiles[$0] }, inOrder.map(\.value.window))
    }
}
