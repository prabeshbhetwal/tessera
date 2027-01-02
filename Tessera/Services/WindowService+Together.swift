import AppKit
import os
import TesseraCore

/// Coordinates the final main-actor publication with newer actor writes and Undo.
final class WindowGroupCommit: Sendable {
    private enum Status: Sendable, Equatable { case waiting, claimed, published, rejected }
    private let status = OSAllocatedUnfairLock(initialState: Status.waiting)

    var published: Bool { status.withLock { $0 == .published } }
    func invalidate() { status.withLock { if $0 == .waiting { $0 = .rejected } } }

    /// Claim after validating the workspace. The main-actor publication itself does not hold the lock.
    @MainActor func publish(_ publish: (_ claim: () -> Bool) -> Bool) {
        let accepted = publish {
            self.status.withLock {
                guard $0 == .waiting else { return false }
                $0 = .claimed
                return true
            }
        }
        status.withLock { if $0 == .claimed { $0 = accepted ? .published : .rejected } }
    }
}

/// Why a grouped move succeeded or rolled back.
enum GroupMoveOutcome: Sendable, Equatable { case landed, unfitted, refused, cancelled, preflightRefused }

struct GroupMoveResult: Sendable {
    let landed: [CGRect?]
    var undoMarker: Int?
    let outcome: GroupMoveOutcome, usedFallback: Bool
    /// The undo step this move left, to attach its other changes to (`WindowService.attach`); nil when it left none.
    var batch: Int?
    /// Undo took the move back before it finished: the caller takes back what it published or changed for it too.
    var undone = false
    /// Indices of the windows someone else moved first: the user's hand, or a newer command.
    var overtaken: Set<Int> = []
    /// A failed write can still change part of a frame. A retry compares against that
    /// observation without treating it as a successful landing.
    var incompleteWrites: [Int: CGRect] = [:]
}

extension WindowService {
    typealias GroupPublisher = @MainActor @Sendable ([CGRect], WindowGroupCommit) async -> Void

    func invalidateGroupCommits(for key: UndoKey) {
        for pending in pendingGroupCommits.values where pending.keys.contains(key) { pending.commit.invalidate() }
    }

    /// Pre-flight check matching `moveTogetherScoped`'s expected-frame guard without mutating actor state,
    /// so callers can fall back cleanly before bumping layout epochs when any participant is busy or shifted.
    func canBeginGroupMove(_ checks: [(window: WindowRef, expected: CGRect)]) -> Bool {
        checks.allSatisfy { check in
            guard !isMoving(Self.key(for: check.window)) else { return false }
            return frame(of: check.window).map { Self.matches($0, check.expected) } ?? true
        }
    }

    /// Moves every window to its goal at once, so with a snap speed set they glide together, as one undo step: one
    /// ⌃⌥Z puts them all back. Returns where each landed, in `moves` order (nil when its app refused or a newer move
    /// took over), and the undo marker right after the moves. With `gap`, the windows beside one that landed off its
    /// goal follow it (see `follow`), so a fixed-size app such as System Settings leaves no hole in the group. A
    /// default line can set `minimumTileSize` to preserve a size floor as its seams move. Every move runs under one
    /// mutation ticket, so a display or Space change stops the rest of the group. The moves at
    /// `retrying` are asked twice more when refused (a window still loading), inside the same undo step. With
    /// `undoingIfRefused` (each window's frame before), a refusal, unfilled seam or new overlap puts the group back in
    /// the same step and reports nothing landed. Reserved split slots can also require exact landings.
    func moveTogether(_ moves: [(window: WindowRef, goal: CGRect)], primaryHeight: CGFloat, duration: Double,
                      rollbackDuration: Double? = nil, gap: Double? = nil, minimumTileSize: CGSize? = nil,
                      retrying: Set<Int> = [], undoingIfRefused: [CGRect]? = nil, expectedFrames: [CGRect]? = nil,
                      requiringExactLandings: Bool = false, publish: GroupPublisher? = nil)
        async -> (landed: [CGRect?], undoMarker: Int?) {
        let result = await moveTogetherDetailed(
            moves, primaryHeight: primaryHeight, duration: duration, rollbackDuration: rollbackDuration, gap: gap,
            minimumTileSize: minimumTileSize, retrying: retrying, undoingIfRefused: undoingIfRefused,
            expectedFrames: expectedFrames, requiringExactLandings: requiringExactLandings, publish: publish)
        return (result.landed, result.undoMarker)
    }

    func moveTogetherDetailed(_ moves: [(window: WindowRef, goal: CGRect)], primaryHeight: CGFloat, duration: Double,
                              rollbackDuration: Double? = nil, gap: Double? = nil, minimumTileSize: CGSize? = nil,
                              retrying: Set<Int> = [], undoingIfRefused: [CGRect]? = nil, expectedFrames: [CGRect]? = nil,
                              requiringExactLandings: Bool = false, fallbackGoals: [CGRect]? = nil,
                              pinnedIndices: Set<Int> = [], rollbackNeighboursOnly: Bool = false,
                              minimumTileSizes: [Int: CGSize] = [:], followingOnlyOverlaps: Bool = false, tileOn: String? = nil,
                              reserved: [CGRect] = [], publish: GroupPublisher? = nil) async -> GroupMoveResult {
        let ticket = WindowMutationScope.ticket ?? mutationContext.capture()
        return await WindowMutationScope.$ticket.withValue(ticket) {
            await moveTogetherScoped(moves, primaryHeight: primaryHeight, duration: duration, rollbackDuration: rollbackDuration,
                                     gap: gap, minimumTileSize: minimumTileSize, retrying: retrying,
                                     undoingIfRefused: undoingIfRefused, expectedFrames: expectedFrames ?? undoingIfRefused,
                                     requiringExactLandings: requiringExactLandings, fallbackGoals: fallbackGoals,
                                     pinnedIndices: pinnedIndices, rollbackNeighboursOnly: rollbackNeighboursOnly,
                                     minimumTileSizes: minimumTileSizes, followingOnlyOverlaps: followingOnlyOverlaps,
                                     tileOn: tileOn, reserved: reserved, publish: publish)
        }
    }

    private func moveTogetherScoped(_ moves: [(window: WindowRef, goal: CGRect)], primaryHeight: CGFloat, duration: Double,
                                    rollbackDuration: Double?, gap: Double?, minimumTileSize: CGSize?, retrying: Set<Int>,
                                    undoingIfRefused: [CGRect]?, expectedFrames: [CGRect]?, requiringExactLandings: Bool,
                                    fallbackGoals: [CGRect]?, pinnedIndices: Set<Int>, rollbackNeighboursOnly: Bool,
                                    minimumTileSizes: [Int: CGSize], followingOnlyOverlaps: Bool, tileOn: String?,
                                    reserved: [CGRect], publish: GroupPublisher?) async -> GroupMoveResult {
        let none = Array<CGRect?>(repeating: nil, count: moves.count)
        guard await mayWrite() else {
            return GroupMoveResult(landed: none, undoMarker: nil, outcome: .preflightRefused, usedFallback: false)
        }
        // A newer arrangement invalidates the plan for every member. Check before any peer moves,
        // then check again on each window immediately before claiming it in apply.
        if let expectedFrames {
            guard expectedFrames.count == moves.count, zip(moves, expectedFrames).allSatisfy({ move, expected in
                guard !isMoving(Self.key(for: move.window)) else { return false }
                return frame(of: move.window).map { Self.matches($0, expected) } ?? true
            }) else { return GroupMoveResult(landed: none, undoMarker: nil, outcome: .preflightRefused, usedFallback: false) }
        }
        let started = ContinuousClock.now
        let batch = newBatch(tileOn: tileOn)
        var results = await applyResults(moves, primaryHeight: primaryHeight, duration: duration, batch: batch,
                                         expected: expectedFrames)
        /// Where this move last saw each window, for `mayWrite`.
        func seen() -> [(window: WindowRef, frame: CGRect?)] {
            moves.indices.map { (moves[$0].window, results[$0].observed ?? expectedFrames?[$0]) }
        }
        for _ in 0..<2 {
            // Only a refusal is asked again: a move a newer one took over, or Undo cancelled, stays theirs.
            let refused = retrying.filter { results.indices.contains($0) && results[$0].outcome.failed }.sorted()
            guard !refused.isEmpty, !Task.isCancelled, (try? await Task.sleep(for: .milliseconds(400))) != nil,
                  await mayWrite(seen(), settled: Set(moves.indices).subtracting(retrying)) else { break }
            // A window gone unreadable, or dragged to another display during the pause, is not pulled back.
            let topology = (WindowMutationScope.ticket ?? mutationContext.capture()).topology
            let retries = refused.compactMap { index -> (index: Int, frame: CGRect)? in
                guard let now = frame(of: moves[index].window) else { return nil }
                let previous = results[index].observed ?? expectedFrames?[index]
                if let previous, !Self.matches(now, previous) { return nil }
                let here = { (r: CGRect) in topology.key(containing: CoordinateSpace.toAX(r, primaryHeight: topology.primaryHeight)) }
                return here(now) == here(moves[index].goal) ? (index, now) : nil
            }
            guard !retries.isEmpty else { break }
            let again = await applyResults(retries.map { moves[$0.index] }, primaryHeight: primaryHeight,
                                           duration: duration, batch: batch, expected: retries.map(\.frame))
            for (retry, result) in zip(retries, again) { results[retry.index] = result }
        }
        // A window that kept more than its goal lies over its neighbours; one that kept less only leaves a space.
        let overlaps = zip(results, moves).contains { result, move in
            result.outcome.landed.map { $0.width > move.goal.width + 2 || $0.height > move.goal.height + 2 } ?? false
        }
        if let gap, overlaps || !followingOnlyOverlaps, results.allSatisfy({ $0.outcome.landed != nil }) {
            results = await follow(moves, results: results, gap: gap, minimumTileSize: minimumTileSize,
                                   primaryHeight: primaryHeight, duration: duration, batch: batch,
                                   pinnedIndices: pinnedIndices)
        }
        func fits(_ frames: [CGRect?], goals: [CGRect], exact: Bool) -> Bool {
            let missed = Self.unfittedIndices(goals: goals, landed: frames, exact: exact)
            // A pinned app can round down to whole rows or characters without
            // affecting another display. Followers still have to land exactly.
            guard missed.allSatisfy({ index in
                guard exact, pinnedIndices.contains(index), let frame = frames[index] else { return false }
                return goals[index].insetBy(dx: -2, dy: -2).contains(frame)
            }) else { return false }
            if !reserved.isEmpty {
                let followers = frames.indices.filter { !pinnedIndices.contains($0) }.compactMap { frames[$0] }
                guard GroupTiling.keepsClear(followers, of: reserved) else { return false }
            }
            return frames.indices.allSatisfy { index in
                guard let floor = minimumTileSizes[index] ?? (moves.count > 1 ? minimumTileSize : nil) else { return true }
                return frames[index].map { $0.width + 2 >= floor.width && $0.height + 2 >= floor.height } ?? false
            }
        }
        var usedFallback = false, unfitted = false, accepted = true
        if let before = undoingIfRefused {
            let primaryLanded = results.map { $0.outcome.landed }
            let primaryAllLanded = primaryLanded.allSatisfy { $0 != nil }
            accepted = before.count == moves.count && fits(primaryLanded, goals: moves.map(\.goal), exact: requiringExactLandings)
            if !accepted, primaryAllLanded, !Task.isCancelled, !cancelledBatches.contains(batch),
               let fallback = fallbackGoals, fallback.count == moves.count, await mayWrite(seen()) {
                results = await applyResults(zip(moves, fallback).map { (window: $0.window, goal: $1) },
                                             primaryHeight: primaryHeight, duration: duration, batch: batch,
                                             expected: results.map(\.observed))
                usedFallback = true
                let fallbackLanded = results.map { $0.outcome.landed }
                accepted = fits(fallbackLanded, goals: fallback, exact: true)
                unfitted = !accepted && fallbackLanded.allSatisfy { $0 != nil }
            } else if !accepted, primaryAllLanded {
                unfitted = true
            }
        }
        let landed = results.map { $0.outcome.landed }
        if accepted, let publish {
            let verified = landed.compactMap { $0 }
            accepted = !Task.isCancelled && !cancelledBatches.contains(batch)
                && verified.count == moves.count && moves.indices.allSatisfy { index in
                    let window = moves[index].window
                    let key = Self.key(for: window)
                    guard !isMoving(key), let actual = frame(of: window), Self.near(actual, verified[index]) else { return false }
                    return undoingIfRefused.map { Self.near($0[index], actual) } == true
                        || undo.latestMoveBelongs(to: batch, for: key)
                }
            if accepted {
                let commit = WindowGroupCommit()
                pendingGroupCommits[batch] = (Set(moves.map { Self.key(for: $0.window) }), commit)
                await publish(verified, commit)
                pendingGroupCommits[batch] = nil
                accepted = commit.published
            }
        }
        // Undo can take the unmerged batch while the workspace checks or publishes the cohort on the main actor, or while
        // the windows go back, so it is asked about here, after the last wait.
        func finished(_ landed: [CGRect?], _ outcome: GroupMoveOutcome) -> GroupMoveResult {
            let undone = cancelledBatches.contains(batch), marker = mergeMoves(batch)
            var incomplete: [Int: CGRect] = [:]
            // A refused rollback can leave a landing or a partial write behind.
            // Successful rollbacks have already removed their batch.
            if !undone, undoingIfRefused == nil || !accepted {
                for i in results.indices where (results[i].outcome.failed || !accepted) && landed[i] == nil
                    && undo.latestMoveBelongs(to: batch, for: Self.key(for: moves[i].window)) {
                    // Use the observation recorded by apply while it still owned the
                    // window. A fresh frame read here could pick up a hand adjustment.
                    incomplete[i] = placement(of: moves[i].window, after: started, primaryHeight: primaryHeight)
                }
            }
            return GroupMoveResult(landed: undone ? none : landed, undoMarker: undone ? nil : marker,
                                   outcome: undone ? .cancelled : outcome, usedFallback: usedFallback,
                                   batch: undo.holds(batch: batch) ? batch : nil, undone: undone,
                                   overtaken: Set(results.indices.filter { results[$0].outcome == .superseded }),
                                   incompleteWrites: incomplete)
        }
        if !accepted, !cancelledBatches.contains(batch), let before = undoingIfRefused, before.count == moves.count {
            // Undo, a newer command or a changed display owns its windows. Roll back only verified landings
            // and partial writes in this batch; never take a superseded window back.
            var wasCancelled = Task.isCancelled || results.contains { $0.outcome == .superseded }
            let keepPinned = rollbackNeighboursOnly && !pinnedIndices.isEmpty && !wasCancelled
                && pinnedIndices.allSatisfy { moves.indices.contains($0) && results[$0].outcome.landed != nil }
            // A window the user moved meanwhile is no longer where it was last seen, so it is left there.
            if !Task.isCancelled, await mayPutBack(seen()) {
                let back = moves.indices.filter { index in
                    if keepPinned, pinnedIndices.contains(index) { return false }
                    guard !isMoving(Self.key(for: moves[index].window)),
                          let now = frame(of: moves[index].window), !Self.near(now, before[index]) else { return false }
                    guard let observed = results[index].observed else { return false }
                    return Self.near(now, observed)
                }
                let returned = await applyResults(back.map { (window: moves[$0].window, goal: before[$0]) },
                                       primaryHeight: primaryHeight, duration: rollbackDuration ?? duration, batch: batch,
                                       expected: back.map { results[$0].observed }, requiringBatchOwnership: true)
                // A newer move can also take a window on its way back.
                wasCancelled = wasCancelled || Task.isCancelled || returned.contains { $0.outcome == .superseded }
            }
            if keepPinned {
                let returnedKeys = Set(moves.indices.compactMap { index -> UndoKey? in
                    guard !pinnedIndices.contains(index) else { return nil }
                    guard frame(of: moves[index].window).map({ Self.near($0, before[index]) }) == true else { return nil }
                    return Self.key(for: moves[index].window)
                })
                undo.removeKeys(returnedKeys, fromBatch: batch)
                let partial = moves.indices.map { pinnedIndices.contains($0) ? results[$0].outcome.landed : nil }
                return finished(partial, .unfitted)
            }
            let allBack = moves.indices.allSatisfy { index in
                results[index].outcome == .superseded ||
                    (frame(of: moves[index].window).map { Self.near($0, before[index]) } ?? false)
            }
            if allBack { _ = undo.takeBatch(batch) }
            return finished(none, wasCancelled ? .cancelled : unfitted ? .unfitted : .refused)
        }
        return finished(accepted ? landed : none, accepted ? .landed : .refused)
    }

    /// Members that leave a row or column unfilled, or overlap beyond the requested geometry.
    static func unfittedIndices(goals: [CGRect], landed: [CGRect?], exact: Bool = false) -> Set<Int> {
        guard goals.count == landed.count else { return Set(goals.indices) }
        if exact {
            return Set(goals.indices.filter { index in landed[index].map { !matches($0, goals[index]) } ?? true })
        }
        if let line = SplitLinePlacement(goals: goals) { return line.unfittedIndices(landed: landed) }
        if goals.count == 1, let frame = landed[0], !frame.insetBy(dx: -2, dy: -2).contains(goals[0]) { return [0] }
        var indices = Set(landed.indices.filter { landed[$0] == nil })
        for i in goals.indices {
            for j in goals.indices.dropFirst(i + 1) {
                guard let a = landed[i], let b = landed[j] else { continue }
                let actual = a.intersection(b), expected = goals[i].intersection(goals[j])
                if actual.width > 2, actual.height > 2,
                   expected.isNull || actual.width > expected.width + 2 || actual.height > expected.height + 2 {
                    indices.formUnion([i, j])
                }
            }
        }
        return indices
    }

    /// Refits a single row or column after each newly discovered app size constraint. Other arrangements
    /// follow their adjacent edges. Every correction stays in the same undo batch as the initial tile.
    func follow(_ moves: [(window: WindowRef, goal: CGRect)], landed: [CGRect?], gap: Double, primaryHeight: CGFloat,
                duration: Double, batch: Int) async -> [CGRect?] {
        let results = landed.map { Attempt(outcome: $0.map(ApplyResult.applied) ?? .superseded, observed: $0) }
        return await follow(moves, results: results, gap: gap, primaryHeight: primaryHeight, duration: duration,
                            batch: batch).map { $0.outcome.landed }
    }

    private func follow(_ moves: [(window: WindowRef, goal: CGRect)], results: [Attempt], gap: Double,
                        minimumTileSize: CGSize? = nil, primaryHeight: CGFloat, duration: Double, batch: Int,
                        pinnedIndices: Set<Int> = []) async -> [Attempt] {
        let goals = moves.map(\.goal)
        guard results.indices.contains(where: { index in
            results[index].outcome.landed.map { !Self.matches($0, goals[index]) } ?? false
        }) else { return results }
        var line = pinnedIndices.isEmpty ? SplitLinePlacement(goals: goals, minimumSize: minimumTileSize) : nil
        var result = results
        var requested = goals
        // The first pass can expose a new bound on a neighbour. Allow at most one discovery per member
        // plus the final placement, and stop immediately if the next request repeats the last one.
        for _ in 0...moves.count {
            guard !Task.isCancelled, !cancelledBatches.contains(batch) else { break }
            let landed = result.map { $0.outcome.landed }
            let followed: [CGRect]
            if line != nil {
                guard let fitted = line?.fit(requested: requested, landed: landed.compactMap { $0 }) else { break }
                followed = fitted
            } else { followed = SplitReflow.following(goals: goals, landed: landed, gap: gap) }
            let again = moves.indices.filter { index in
                guard !pinnedIndices.contains(index), let actual = landed[index] else { return false }
                // The non-linear follower leaves a constrained window's own original goal in its result.
                return (line != nil || followed[index] != goals[index]) && !Self.matches(actual, followed[index])
            }
            guard again.contains(where: { !Self.matches(requested[$0], followed[$0]) }),
                  await mayWrite(moves.indices.map { (moves[$0].window, result[$0].observed) }) else { break }
            let refreshed = await applyResults(again.map { (window: moves[$0].window, goal: followed[$0]) },
                                               primaryHeight: primaryHeight, duration: duration, batch: batch,
                                               expected: again.map { landed[$0] })
            for (index, attempt) in zip(again, refreshed) { requested[index] = followed[index]; result[index] = attempt }
            if line == nil { break }
        }
        return result
    }

    /// Same frame within 2 pt (apps round to whole points).
    static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    private struct Attempt: Sendable {
        let outcome: ApplyResult
        /// Last readable frame when our write finished, including a partial write that failed.
        let observed: CGRect?
        static let superseded = Attempt(outcome: .superseded, observed: nil)
    }

    private func applyObserved(_ goal: CGRect, to window: WindowRef, primaryHeight: CGFloat, duration: Double,
                               batch: Int, expected: CGRect?, requiringBatchOwnership: Bool) async -> Attempt {
        var outcome: ApplyResult
        repeat {
            outcome = await apply(goal, to: window, primaryHeight: primaryHeight, crossingDisplays: false,
                                  duration: duration, batch: batch, expectedFrame: expected,
                                  requiringBatchOwnership: requiringBatchOwnership)
            // A window dragged by the time the button is up stays the user's.
            guard outcome == .heldByMouse else { break }
            let goOn = requiringBatchOwnership ? await mayPutBack() : await mayWrite([(window, expected)])
            if !goOn { outcome = .superseded }
        } while outcome == .heldByMouse
        return Attempt(outcome: outcome, observed: outcome.failed ? frame(of: window) : outcome.landed)
    }

    private func applyResults(_ moves: [(window: WindowRef, goal: CGRect)], primaryHeight: CGFloat, duration: Double,
                              batch: Int, expected: [CGRect?]? = nil, requiringBatchOwnership: Bool = false) async -> [Attempt] {
        await withTaskGroup(of: (Int, Attempt).self) { group in
            for (index, move) in moves.enumerated() {
                let expectedFrame = expected.flatMap { $0.count == moves.count ? $0[index] : nil }
                group.addTask {
                    (index, await self.applyObserved(move.goal, to: move.window, primaryHeight: primaryHeight,
                                                     duration: duration, batch: batch, expected: expectedFrame,
                                                     requiringBatchOwnership: requiringBatchOwnership))
                }
            }
            var results = [Attempt](repeating: .superseded, count: moves.count)
            for await (index, result) in group { results[index] = result }
            return results
        }
    }
}

extension SettingsModel {
    /// Seconds a window takes to glide to a new frame: the snap speed, or 0 with Reduce Motion on.
    var glideSeconds: Double { reducesMotion() ? 0 : settings.snapSeconds }
    /// Seconds a window takes to roll back when a group layout cannot fit.
    var rollbackSeconds: Double { settings.splitInstantRollback ? 0 : glideSeconds }
}
