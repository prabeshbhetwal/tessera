import AppKit
import TesseraCore

/// Writing the frames of one Undo step back. Each window's reads and writes run on its app's `FrameWriteLane`, so a
/// slow app holds up neither the actor nor the other apps' windows.
extension WindowService {
    private typealias Claimed = (move: WindowUndoHistory.Move, goal: CGRect, generation: Int, permit: FrameWritePermit, resting: RestingFrame)

    /// What one window's restore observed, in AX coordinates.
    private struct RestoredFrame: Sendable {
        let touched: Set<String>
        let leaving: CGRect?
        /// Nil when the restore stopped before writing.
        var attempt: (error: AXError?, actual: CGRect?)?
        /// It took the size its app gives it at the goal, which a Redo accepts for a move that had never landed.
        var isPlaced = false
        /// Someone moved the window after Undo left it, so a Redo wrote nothing.
        var movedByHand = false
        /// The window has closed although its app still answers for it, so a Redo wrote nothing.
        var isClosed = false
    }

    /// Puts each window of `moves` back. Nil when every window is gone, so the caller tries the step before. A move
    /// leaves the history only once its window is seen back in place. `resting` is where the moves Undo has just stopped
    /// had found their windows. Redo comes through here too (`redoing`), and keeps its own unfinished moves.
    func restore(_ moves: [WindowUndoHistory.Move], order: Int, changes: UndoStepChanges?,
                 resting: [UndoKey: RestingFrame] = [:], origins: [UndoKey: RestingFrame.Value] = [:],
                 excluding: Set<String>, redoing: RedoSteps.Step? = nil) async -> UndoResult? {
        let ticket = WindowMutationScope.ticket ?? mutationContext.capture()
        let displays = ticket.topology.recoveryDisplays
        var excluded = false
        var claimed: [Claimed] = []
        var newer: [WindowUndoHistory.Move] = []
        var overtaken: [WindowRef] = []
        // Claim every window in this actor turn: an older move stops here, and a newer one takes over.
        for move in moves {
            if let id = move.ref.bundleID, excluding.contains(id) {
                excluded = true
                // Keep excluded-app Undo steps on the stack so older unrelated steps are preserved.
                if redoing == nil { newer.append(move) }
                continue
            }
            // A command since then has put this window somewhere else: it stays there, and this move stays undoable.
            if inFlight[move.key].map({ $0.order > order }) ?? false || undo.hasMove(of: move.key, after: order) {
                newer.append(move)
                overtaken.append(move.ref)
                continue
            }
            invalidateGroupCommits(for: move.key)
            // A former display may have moved or disconnected. Undo uses the current physical display if identifiable,
            // or brings the old title bar within reach on a remaining screen.
            let goal = move.placement?.resolved(in: displays) ?? WindowRecovery.frame(move.frame, displays: displays.map(\.visibleBounds))
            let start = resting[move.key] ?? glideStart[move.key] ?? RestingFrame()
            let (generation, permit) = claim(move.key, from: start)
            inFlight[move.key] = nil
            if redoing == nil { undoReports.taken[move.key] = (Date(), true) }
            claimed.append((move, goal, generation, permit, start))
        }
        let written = await write(claimed, ticket: ticket, redoing: redoing)

        var restored: [CGRect] = [], alreadyInPlace = 0, handedOver = false, movedByHand = false
        // Why the windows in `retry` stayed: their app refused, or this Undo was no longer theirs to write.
        var refusal: WindowRef?, stopped: (window: WindowRef, displays: Set<String>)?
        var retry: [WindowUndoHistory.Move] = []
        var frames: [CGRect] = []
        var reversed: [ReversedMove] = [], kept: [(move: WindowUndoHistory.Move, standing: CGRect?)] = []
        var retryOrigins = origins
        func reverse(_ claim: Claimed, from leaving: CGRect?, to standing: CGRect) {
            let origin = origins[claim.move.key]
            guard let leaving = origin?.frame ?? leaving, AX.isUsableFrame(leaving) else { return }
            reversed.append(ReversedMove(move: (claim.move.key, claim.move.ref, leaving, origin?.placement ?? ticket.topology.placement(leaving)),
                                         standing: (standing, ticket.topology.placement(standing))))
        }
        for (claim, result) in zip(claimed, written) {
            let window = claim.move.ref
            guard release(claim.move.key, generation: claim.generation) else {
                // A newer move has the window. If it found it back in place, its own undo step goes there; otherwise
                // this one is still to be undone.
                overtaken.append(window)
                if claim.resting.value.map({ Self.matches($0.frame, claim.goal) }) ?? false {
                    handedOver = true
                    reverse(claim, from: result.leaving, to: claim.goal)
                } else { newer.append(claim.move) }
                continue
            }
            if result.movedByHand {
                movedByHand = true
                overtaken.append(window)
                newer.append(claim.move)
                continue
            }
            // Like a window that is gone, it leaves the step.
            if result.isClosed { continue }
            let stillCurrent = !Task.isCancelled && mutationContext.isCurrent(ticket, on: result.touched, refreshSpaces: true)
            func keep() {
                if redoing == nil, retryOrigins[claim.move.key] == nil, let from = result.leaving, AX.isUsableFrame(from),
                   let attempt = result.attempt, attempt.actual.map({ !Self.matches(from, $0) }) ?? true {
                    retryOrigins[claim.move.key] = (from, ticket.topology.placement(from))
                }
                retry.append(claim.move)
                kept.append((claim.move, result.attempt?.actual ?? result.leaving))
                if stillCurrent { refusal = refusal ?? window }
                else { stopped = (stopped?.window ?? window, result.touched.union(stopped?.displays ?? [])) }
            }
            guard let (error, actual) = result.attempt else { keep(); continue }
            let verified = stillCurrent && (result.isPlaced || actual.map { Self.matches($0, claim.goal) } ?? false)
            if let actual {
                let moved = result.leaving.map { !Self.matches($0, actual) } ?? true
                // Only verified restores leave Undo and enter Redo; an unverified partial write stays in `retry`.
                if verified || (redoing != nil && moved) { reverse(claim, from: result.leaving, to: actual) }
                if moved {
                    frames += [result.leaving, actual].compactMap { $0 }
                        .map { CoordinateSpace.fromAX($0, primaryHeight: ticket.topology.primaryHeight) }
                }
                // Even a cancelled glide that never left its starting frame confirms the newest placement.
                if stillCurrent && (moved || verified) {
                    rememberPlacement(actual, of: window, from: result.leaving)
                    // Set for a Redo and never for an Undo: the person wants the windows where a Redo puts them, but not
                    // wherever an app stopped halfway.
                    if verified, let leaving = result.leaving, let placed = WindowMutationScope.placed {
                        let height = ticket.topology.primaryHeight
                        placed.note(window, from: CoordinateSpace.fromAX(leaving, primaryHeight: height),
                                    to: CoordinateSpace.fromAX(actual, primaryHeight: height))
                    }
                }
            }
            if verified, let actual {
                restored.append(CoordinateSpace.fromAX(actual, primaryHeight: ticket.topology.primaryHeight))
                if let leaving = result.leaving, Self.matches(leaving, actual) { alreadyInPlace += 1 }
            } else if actual != nil || (error.map { !Self.isGone(window, error: $0) } ?? true) {
                keep()
            }
        }
        // Once any window has gone back (even to be moved on from there), so does the rest of what the command did.
        let undone = !restored.isEmpty || handedOver
        if redoing == nil {
            undo.reinstate(retry + newer, order: order, changes: undone ? nil : changes, origins: retryOrigins)
        }
        let refused = retry.map(\.ref)
        let outcome: UndoOutcome
        if !restored.isEmpty { outcome = .restored }
        else if let refusal { outcome = .refused(refusal) }
        else if movedByHand { outcome = .nothing }
        else if let window = overtaken.first { outcome = .overtaken(window) }
        else if let stopped {
            outcome = if mutationContext.isOvertaken(ticket, on: stopped.displays) { .overtaken(stopped.window) }
                else if mutationContext.acceptingLayoutChange(ticket, on: stopped.displays) != nil { .layoutChanged }
                else { .changed }
        }
        else if excluded { outcome = .nothing }
        else { return nil }
        return UndoResult(outcome: outcome, frames: frames, restored: restored, alreadyInPlace: alreadyInPlace,
                          leftOn: (retry + newer).first.flatMap { ticket.topology.key(containing: $0.frame) },
                          changes: undone ? changes : nil, refused: refused, overtaken: overtaken, reversed: reversed, kept: kept,
                          movedByHand: movedByHand)
    }

    private func write(_ claimed: [Claimed], ticket: WindowMutationContext.Ticket, redoing: RedoSteps.Step?) async -> [RestoredFrame] {
        await withTaskCancellationHandler {
            await withTaskGroup(of: (Int, RestoredFrame).self) { group in
                for (index, claim) in claimed.enumerated() {
                    let (window, goal, permit, resting) = (claim.move.ref, claim.goal, claim.permit, claim.resting)
                    let redo = redoing?.moves.first { $0.window == claim.move.key }?.move
                    group.addTask { [readFrame, writeOverride, enhancedUI, mutationContext, windowRows, facts] in
                        (index, await FrameWriteLane.run(for: window.pid) {
                            if redo != nil, Self.isPutAway(window, rows: windowRows, facts: facts) {
                                return RestoredFrame(touched: [], leaving: nil, isClosed: true)
                            }
                            return Self.putBack(window, to: goal, ticket: ticket, context: mutationContext, permit: permit, resting: resting, redo: redo,
                                         readFrame: readFrame, writeOverride: writeOverride, enhancedUI: enhancedUI)
                        })
                    }
                }
                var results = [RestoredFrame](repeating: RestoredFrame(touched: [], leaving: nil), count: claimed.count)
                for await (index, result) in group { results[index] = result }
                return results
            }
        } onCancel: {
            for claim in claimed { claim.permit.revoke() }
        }
    }

    /// Runs on the window's `FrameWriteLane`, after any revoked request already in Mach IPC has left it.
    private static func putBack(_ window: WindowRef, to goal: CGRect, ticket: WindowMutationContext.Ticket,
                                context: WindowMutationContext, permit: FrameWritePermit, resting: RestingFrame, redo: RedoMove?,
                                readFrame: @Sendable (WindowRef) -> CGRect?,
                                writeOverride: (@Sendable (CGRect, WindowRef, Bool) -> Bool)?,
                                enhancedUI: EnhancedUI) -> RestoredFrame {
        AXUIElementSetMessagingTimeout(window.element, timeout)
        let leaving = readFrame(window)
        if let leaving, AX.isUsableFrame(leaving) { resting.found(leaving, in: ticket.topology) }
        let touched = Set([leaving, goal].compactMap { $0 }.compactMap { ticket.topology.key(containing: $0) })
        var result = RestoredFrame(touched: touched, leaving: leaving)
        guard AX.isUsableFrame(goal), permit.isCurrent,
              context.isCurrent(ticket, on: touched, refreshSpaces: true) else { return result }
        // Off and on again within this one lane job, so it can't disturb a sibling window's glide, whose own
        // suppression (`beginSuppressingEnhancedUI`) goes through the same lane.
        let enhanced = enhancedUI.isOn(window.pid)
        if enhanced { enhancedUI.set(window.pid, false) }
        defer { if enhanced { enhancedUI.set(window.pid, true) } }
        func write(_ frame: CGRect, positionOnly: Bool = false) -> AXError? {
            if let writeOverride { return writeOverride(frame, window, !positionOnly) ? nil : .cannotComplete }
            return writeFrame(frame, on: window, crossingDisplays: true, positionOnly: positionOnly) {
                permit.isCurrent && context.isCurrent(ticket, on: touched)
            }
        }
        // Read again: other windows of the step, or this app, may have kept the Redo waiting since it last looked.
        if let redo, let now = readFrame(window), redo.hasLeft(for: now, displays: ticket.topology.recoveryDisplays) {
            result.movedByHand = true
            return result
        }
        if writeOverride == nil, AX.isFullScreen(window.element) == true {
            result.attempt = (.cannotComplete, leaving)
            return result
        }
        var error = write(goal)
        var actual = readFrame(window).flatMap { AX.isUsableFrame($0) ? $0 : nil }
        if redo?.neverLanded == true, let leaving, let now = actual, !matches(now, goal) {
            let end = finish(goal, from: leaving, in: ticket.topology, read: { readFrame(window) }, move: { _ = write($0, positionOnly: true) })
            (actual, result.isPlaced) = (end?.actual, end?.isPlaced ?? false)
        } else if error == nil, writeOverride == nil, let now = actual, !matches(now, goal) {
            // Asynchronous apps (Electron, Chrome, Safari) can apply frame writes 10–30 ms after AX returns `.success`.
            for attempt in 0..<2 {
                Thread.sleep(forTimeInterval: 0.04)
                guard permit.isCurrent, context.isCurrent(ticket, on: touched) else { break }
                if let settled = readFrame(window), AX.isUsableFrame(settled) {
                    actual = settled
                    if matches(settled, goal) { break }
                }
                if attempt == 0 {
                    error = write(goal)
                    if error != nil { break }
                    if let settled = readFrame(window), AX.isUsableFrame(settled) {
                        actual = settled
                        if matches(settled, goal) { break }
                    }
                }
            }
        }
        if let actual, matches(actual, goal) { resting.landed(actual, in: ticket.topology) }
        result.attempt = (error, actual)
        return result
    }
}
