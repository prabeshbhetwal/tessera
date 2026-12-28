import AppKit
import TesseraCore

/// ⌃⌥Z. Kept apart from `WindowService.swift` for its line limit.
extension WindowService {
    /// True when at least one completed or in-flight move is available to undo.
    var hasUndoSteps: Bool {
        undo.lastOrder >= 0 || !inFlight.isEmpty
    }

    /// Current latest undo marker when an undoable step exists and no newer move is in flight.
    var latestUndoMarker: Int? {
        let latestOrder = undo.lastOrder
        guard latestOrder >= 0,
              !inFlight.values.contains(where: { $0.order >= latestOrder }),
              !batchOrders.values.contains(where: { $0 >= latestOrder }) else { return nil }
        return undo.marker
    }

    /// Undoes the most recent step: one move, or every window of a tile. A move still under way (gliding, or a Tile
    /// whose windows are still landing) counts as the most recent: it stops and goes back. Windows of apps in
    /// `excluding` (excluded after the move) are left alone. A step whose windows are all gone is dropped and the one
    /// before it tried; live windows that did not restore stay available for another Undo. A step held only
    /// by excluded apps stops Undo there, preserving older unrelated steps.
    func undoLast(excluding: Set<String> = [], expectedMarker: Int? = nil, expectedDisplay: String? = nil) -> UndoOutcome {
        lastUndoneFrames = []
        lastRestored = []
        if let expectedDisplay {
            guard let ticket = WindowMutationScope.ticket,
                  mutationContext.isCurrent(ticket, on: [expectedDisplay], refreshSpaces: true) else { return .nothing }
        }
        if let expectedMarker {
            let previousOrder = undo.lastOrder
            guard undo.marker == expectedMarker, previousOrder >= 0,
                  !inFlight.values.contains(where: { $0.order >= previousOrder }),
                  !batchOrders.values.contains(where: { $0 >= previousOrder }) else { return .nothing }
        }
        var unfinished = takeUnfinishedMoves()
        while let step = unfinished ?? undo.popStep() {
            unfinished = nil
            if let outcome = restore(step.moves, order: step.order, excluding: excluding) { return outcome }
            if expectedMarker != nil { return .nothing }
        }
        return .nothing
    }

    /// The outcome and display frames must belong to the same actor operation.
    func undoLastWithFrames(excluding: Set<String>, expectedMarker: Int?, expectedDisplay: String? = nil) -> (outcome: UndoOutcome, frames: [CGRect], restored: [CGRect]) {
        let outcome = undoLast(excluding: excluding, expectedMarker: expectedMarker, expectedDisplay: expectedDisplay)
        return (outcome, lastUndoneFrames, lastRestored)
    }

    /// The latest command when it hasn't finished: a move still gliding, or a batch (a Tile) with moves still under way
    /// or not yet merged. Its moves stop and come back with what the batch already landed; the batch is cancelled so
    /// nothing more of it lands. Nil when the latest command is finished, so Undo pops the latest step instead.
    private func takeUnfinishedMoves() -> (moves: [WindowUndoHistory.Move], order: Int)? {
        let latestInFlight = inFlight.values.max { $0.order < $1.order }
        let batch: Int?
        let order: Int
        if let latestInFlight, latestInFlight.order >= undo.lastOrder {
            batch = latestInFlight.batch
            order = latestInFlight.order
        } else if let last = undo.lastBatch, let started = batchOrders[last] {
            batch = last
            order = started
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
        for (key, move) in stopping.sorted(by: { $0.value.generation < $1.value.generation }) {
            moves.append((key, move.window, move.before, move.placement))
            // Dropping its generation makes its glide or re-check stop (see `glide` and `apply`).
            writePermits.removeValue(forKey: key)?.revoke()
            generations[key] = nil
            glideStart[key] = nil
            inFlight[key] = nil
        }
        var seen = Set<UndoKey>()
        return (moves.filter { seen.insert($0.key).inserted }, order)
    }

    /// Puts each window of `moves` back. Nil when every window is gone, so the caller tries the step before.
    private func restore(_ moves: [WindowUndoHistory.Move], order: Int, excluding: Set<String>) -> UndoOutcome? {
        let ticket = WindowMutationScope.ticket ?? mutationContext.capture()
        let topology = ticket.topology
        let displays = topology.recoveryDisplays
        var restored = false
        var retry: [WindowUndoHistory.Move] = []
        var excluded = false
        for move in moves {
            if let id = move.ref.bundleID, excluding.contains(id) { excluded = true; continue }
            invalidateGroupCommits(for: move.key)
            writePermits.removeValue(forKey: move.key)?.revoke()
            generations[move.key] = nil
            glideStart[move.key] = nil
            inFlight[move.key] = nil

            // A former display may have moved or disconnected. Undo uses the current physical display if identifiable,
            // or brings the old title bar within reach on a remaining screen.
            let goal = move.placement?.resolved(in: displays) ?? WindowRecovery.frame(move.frame, displays: displays.map(\.bounds))
            // If a revoked request was already in Mach IPC, read after it leaves this PID's lane.
            let leaving = if writeOverride == nil {
                FrameWriteLane.queue(for: move.ref.pid).sync { readFrame(move.ref) }
            } else {
                readFrame(move.ref)
            }
            let touched = Set([leaving, goal].compactMap { $0 }.compactMap { topology.key(containing: $0) })
            let valid = { [mutationContext] in
                !Task.isCancelled && mutationContext.isCurrent(ticket, on: touched)
            }
            guard AX.isUsableFrame(goal), valid(), mutationContext.isCurrent(ticket, on: touched, refreshSpaces: true) else {
                retry.append(move)
                continue
            }
            let error = setFrame(goal, on: move.ref, crossingDisplays: true, valid: valid)
            let actual = readFrame(move.ref).flatMap { AX.isUsableFrame($0) ? $0 : nil }
            let stillCurrent = valid() && mutationContext.isCurrent(ticket, on: touched, refreshSpaces: true)
            let verified = stillCurrent && (actual.map { Self.matches($0, goal) } ?? false)
            if let actual {
                let moved = leaving.map { !Self.matches($0, actual) } ?? true
                if moved {
                    for end in [leaving, actual].compactMap({ $0 }) {
                        lastUndoneFrames.append(CoordinateSpace.fromAX(end, primaryHeight: topology.primaryHeight))
                    }
                }
                // Even a cancelled glide that never left its starting frame confirms the newest placement.
                if stillCurrent && (moved || verified) { rememberPlacement(actual, of: move.ref) }
            }
            if verified {
                restored = true
                lastRestored += [actual].compactMap { $0 }.map { CoordinateSpace.fromAX($0, primaryHeight: topology.primaryHeight) }
            } else if actual != nil || (error.map { !Self.isGone(move.ref, error: $0) } ?? true) {
                retry.append(move)
            }
        }
        undo.reinstate(retry, order: order)
        if restored { return .restored }
        if let refused = retry.first { return .refused(refused.ref) }
        return excluded ? .nothing : nil
    }
}
