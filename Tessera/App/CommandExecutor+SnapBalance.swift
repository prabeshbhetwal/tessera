import AppKit
import TesseraCore

/// A Ring or hotkey snap that moves the neighbours to make room. `CommandExecutor+SnapLanding.swift` records the result.
extension CommandExecutor {
    /// Attempts a balanced Ring/shortcut snap. Returns `nil` when standard single-window placement should run instead.
    func placeWithRebalance(_ window: WindowRef, current: CGRect?, goal: CGRect,
                            destinationKey: String?, ticket original: WindowMutationContext.Ticket) async -> ApplyResult? {
        guard snapMovesNeighbours(of: window) else { return nil }
        guard let destDisplay = destinationDisplay(destinationKey: destinationKey, goal: goal),
              original.topology.contains(destDisplay) else { return nil }
        let destKey = destDisplay.id.storageKey

        // Focus moves (`Maximize`, `Center`) pause the background group rather than relinquishing or crushing it.
        if SnapBalance.isFocusMove(goal, on: destDisplay) {
            guard splitWatcher.activeManagedCohort(on: destKey, ticket: original) != nil else { return nil }
            var relevant: Set<String> = [destKey]
            if let current, let src = original.topology.key(containing: CoordinateSpace.toAX(current, primaryHeight: original.topology.primaryHeight)) {
                relevant.insert(src)
            }
            let interrupted = relevant.map { splitWatcher.snapshotWorkspace($0, ticket: original) }
            guard mayClaimLayout else { return .superseded }
            guard let next = windows.mutationContext.overridingLayouts(original, on: relevant) else {
                return stopped(original, on: relevant)
            }
            splitWatcher.explicitLayout(on: relevant, ticket: next)
            splitWatcher.pauseForFocus(on: destKey, ticket: next)
            return await placeAlone(window, goal: goal, destinationKey: destinationKey, ticket: next, interrupted: interrupted)
        }

        // Gather the destination candidate cohort and remember which apps were already watched before this snap.
        let near = await snapNeighbours(of: window, on: destDisplay, ticket: original)
            ?? SnapNeighbours(windows: [], cohort: nil, isComplete: true, reserved: snapReservations(on: destKey, ticket: original))
        let preSnapWatchedBundles = Set((near.cohort ?? []).compactMap(\.window.bundleID))
        let targetFrame = if let current { current } else { await windows.frame(of: window) ?? goal }
        // An unread window may occupy the very slot a follower would move into.
        // The requested snap and a complete source can still proceed independently.
        let destGoals = near.isComplete ? SnapBalance.makingRoom(
            for: goal, from: targetFrame, others: near.windows.map(\.frame), on: destDisplay,
            assumeLoose: near.cohort == nil, reserved: near.reserved) ?? [goal] : [goal]
        var candidates: ManagedWindowGroup = [(window, targetFrame)] + near.windows.prefix(destGoals.count - 1)

        // Check whether the snapped window left a different tiled display that should also rebalance in the same undo step.
        var sourceInfo: SnapSource?
        if let current,
           let sourceDisplay = displays.displays.display(at: CGPoint(x: current.midX, y: current.midY)),
           sourceDisplay.id.storageKey != destKey, original.topology.contains(sourceDisplay),
           let cohort = splitWatcher.activeManagedCohort(on: sourceDisplay.id.storageKey, ticket: original),
           cohort.contains(where: { $0.window == window }),
           let source = await snapNeighbours(of: window, on: sourceDisplay, ticket: original),
           source.cohort?.map(\.window) == cohort.map(\.window) {
            let safe = await canFillAfterSnap(window, current: current, leaving: sourceDisplay,
                                              neighbours: source, ticket: original)
            let left = source.isComplete ? source.windows
                : SplitWatchers.placing(cohort.filter { $0.window != window }, as: source.windows)
            let goals = safe ? SnapBalance.fillingSpace(leftBy: current, survivors: left.map(\.frame),
                                                        on: sourceDisplay, reserved: source.reserved) : nil
            sourceInfo = SnapSource(display: sourceDisplay, survivors: left, reserved: source.reserved, goals: goals ?? [])
        }
        guard destGoals.count > 1 || sourceInfo != nil || !near.reserved.isEmpty else { return nil }

        let destMoves = zip(candidates, destGoals).map { (window: $0.window, goal: $1) }
        let srcMoves = sourceInfo.map { zip($0.survivors, $0.goals).map { (window: $0.window, goal: $1) } } ?? []
        var allMoves = destMoves + srcMoves
        // The explicit target can be a small manual snap. Only peers moved by rebalancing must meet the floor.
        let minTile = GroupTiling.minimumTileSize(on: destDisplay)
        var peerMinimums: [Int: CGSize] = [:]
        for index in destMoves.indices.dropFirst() where SnapBalance.moves(candidates[index].frame, to: destMoves[index].goal) {
            peerMinimums[index] = minTile
        }
        if let sourceInfo {
            let floor = GroupTiling.minimumTileSize(on: sourceInfo.display)
            for index in srcMoves.indices where SnapBalance.moves(sourceInfo.survivors[index].frame, to: srcMoves[index].goal) {
                peerMinimums[destMoves.count + index] = floor
            }
        }
        let beforeFrames = candidates.map(\.frame) + (sourceInfo?.survivors.prefix(srcMoves.count).map(\.frame) ?? [])
        // A window dropped by hand stands where it was let go, and goes back to where it was picked up.
        let standing = [WindowMutationScope.handDrag?.now ?? targetFrame] + beforeFrames.dropFirst()

        // A preflight refusal can still leave a source cohort or reserved slots to account for.
        let idle = await windows.canBeginGroupMove(Array(zip(allMoves.map(\.window), standing)))
        let destinationSlots = snapReservations(on: destKey, ticket: original)
        let unchanged = destinationSlots == near.reserved && sourceInfo.map {
            snapReservations(on: $0.display.id.storageKey, ticket: original) == $0.reserved
        } != false
        let keepGroup = sourceInfo != nil || !destinationSlots.isEmpty
        guard (idle && unchanged) || keepGroup else { return nil }
        let reserved = near.reserved + (sourceInfo?.reserved ?? [])
        let exact = !srcMoves.isEmpty || !reserved.isEmpty
        var relevant: Set<String> = [destKey]
        if let srcKey = sourceInfo?.display.id.storageKey { relevant.insert(srcKey) }
        let destBefore = splitWatcher.snapshotWorkspace(destKey, ticket: original)
        let sourceBefore = sourceInfo.map { splitWatcher.snapshotWorkspace($0.display.id.storageKey, ticket: original) }
        var interrupted = [destBefore] + (sourceBefore.map { [$0] } ?? [])
        guard mayClaimLayout else { return .superseded }
        guard let next = windows.mutationContext.overridingLayouts(original, on: relevant) else {
            return stopped(original, on: relevant)
        }
        splitWatcher.explicitLayout(on: relevant, ticket: next)

        var result: GroupMoveResult = await WindowMutationScope.$ticket.withValue(next) {
            guard idle && unchanged else {
                return GroupMoveResult(landed: [], undoMarker: nil, outcome: .preflightRefused, usedFallback: false)
            }
            splitWatcher.beginOwnMove()
            defer { splitWatcher.endOwnMove() }
            return await windows.moveTogetherDetailed(
                allMoves, primaryHeight: next.topology.primaryHeight, duration: model.glideSeconds,
                rollbackDuration: model.rollbackSeconds, gap: exact ? nil : destDisplay.profile.gap,
                undoingIfRefused: beforeFrames, expectedFrames: standing, requiringExactLandings: exact,
                pinnedIndices: [0], rollbackNeighboursOnly: true, minimumTileSizes: peerMinimums, reserved: reserved)
        }

        if result.outcome == .preflightRefused, keepGroup {
            // Keep the target in a batch so Undo can also restore the source membership.
            // No rejected peer participates in this move.
            guard !Task.isCancelled, mayClaimLayout else { return superseded(interrupted, ticket: next) }
            guard windows.mutationContext.isCurrent(next, on: relevant, refreshSpaces: true) else { return stopped(next, on: relevant) }
            sourceInfo?.goals = []
            candidates = [(window, targetFrame)]
            allMoves = [(window, goal)]
            result = await WindowMutationScope.$ticket.withValue(next) {
                splitWatcher.beginOwnMove()
                defer { splitWatcher.endOwnMove() }
                return await windows.moveTogetherDetailed(allMoves, primaryHeight: next.topology.primaryHeight, duration: model.glideSeconds)
            }
        } else if result.outcome == .preflightRefused {
            // If a neighbour shifted in the narrow window after `canBeginGroupMove` while `next` is still current,
            // fall back cleanly to single-window placement under `next` instead of hard-failing or stranding the epoch.
            guard !Task.isCancelled, mayClaimLayout else { return superseded(interrupted, ticket: next) }
            guard windows.mutationContext.isCurrent(next, on: relevant, refreshSpaces: true) else { return stopped(next, on: relevant) }
            let overrides = splitWatcher.manualOverrides(window, goal: goal, ticket: next)
            let extra = overrides.subtracting(relevant)
            var fallbackTicket = next
            if !extra.isEmpty {
                interrupted += extra.map { splitWatcher.snapshotWorkspace($0, ticket: next) }
                guard let expanded = windows.mutationContext.overridingLayouts(next, on: extra) else {
                    return stopped(next, on: relevant.union(extra))
                }
                fallbackTicket = expanded
                splitWatcher.explicitLayout(on: extra, ticket: expanded)
            }
            return await placeAlone(window, goal: goal, destinationKey: destinationKey, ticket: fallbackTicket,
                                    leaving: overrides, interrupted: interrupted)
        }
        if result.outcome == .cancelled || result.overtaken.contains(0) {
            return superseded(interrupted, ticket: next)
        }

        guard let targetLanded = result.landed.first ?? nil else {
            splitWatcher.resumeInterrupted(interrupted, ticket: next)
            return stopped(next, on: relevant, reason: "Couldn’t move window")
        }
        if result.outcome == .landed || result.outcome == .unfitted {
            let undone = await WindowMutationScope.$ticket.withValue(next) {
                await settleBalancedSnap(result, group: candidates, display: destDisplay, before: destBefore,
                                         watchedBundles: preSnapWatchedBundles, source: sourceInfo, sourceBefore: sourceBefore)
            }
            if undone { return .superseded }
        }
        // After the last wait, so a snap that reports meanwhile can't take them.
        snapFollowers = SnapFollowers(allMoves, before: beforeFrames, result: result)
        snapReceipt = MoveReceipt(moved: !CommandExecutor.sameFrame(beforeFrames[0], targetLanded), undoMarker: result.undoMarker)
        return CommandExecutor.sameFrame(targetLanded, goal) ? .applied(targetLanded) : .constrained(targetLanded)
    }

    private func destinationDisplay(destinationKey: String?, goal: CGRect) -> DisplayContext? {
        if let destinationKey, let match = displays.displays.first(where: { $0.id.storageKey == destinationKey }) {
            return match
        }
        return displays.displays.display(at: CGPoint(x: goal.midX, y: goal.midY))
    }
}
