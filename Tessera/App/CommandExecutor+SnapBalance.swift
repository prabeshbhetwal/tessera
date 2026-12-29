import AppKit
import TesseraCore

/// A Ring or hotkey snap that moves the neighbours to make room. `CommandExecutor+SnapLanding.swift` records the result.
extension CommandExecutor {
    /// Attempts a balanced Ring/shortcut snap. Returns `nil` when standard single-window placement should run instead.
    func placeWithRebalance(_ window: WindowRef, current: CGRect?, goal: CGRect,
                            destinationKey: String?, ticket original: WindowMutationContext.Ticket) async -> ApplyResult? {
        let settings = model.settings
        guard settings.learnSplits, settings.splitRebalancesOnSnap else { return nil }
        // Apps in "Never auto-tile" can still be manually placed without touching neighbours or splits.
        if let bundleID = window.bundleID, settings.autoTileExcludedBundleIDs.contains(bundleID) { return nil }

        guard let destDisplay = destinationDisplay(destinationKey: destinationKey, goal: goal),
              original.topology.contains(destDisplay) else { return nil }
        let destKey = destDisplay.id.storageKey
        let usable = GridGeometry.usableFrame(destDisplay.visibleFrame, profile: destDisplay.profile)

        // Focus moves (`Maximize`, `Center`) pause the background group rather than relinquishing or crushing it.
        if SplitBalancer.isFocusMove(goal, usable: usable, gap: destDisplay.profile.gap) {
            guard splitWatcher.activeManagedCohort(on: destKey, ticket: original) != nil else { return nil }
            var relevant: Set<String> = [destKey]
            if let current, let src = original.topology.key(containing: CoordinateSpace.toAX(current, primaryHeight: original.topology.primaryHeight)) {
                relevant.insert(src)
            }
            let interrupted = relevant.map { splitWatcher.snapshotWorkspace($0, ticket: original) }
            guard let next = windows.mutationContext.overridingLayouts(original, on: relevant) else {
                return stopped(original, on: relevant)
            }
            splitWatcher.explicitLayout(on: relevant, ticket: next)
            splitWatcher.pauseForFocus(on: destKey, ticket: next)
            return await placeAlone(window, goal: goal, destinationKey: destinationKey, ticket: next, interrupted: interrupted)
        }

        // Gather the destination candidate cohort and remember which apps were already watched before this snap.
        let existingCohort = splitWatcher.activeManagedCohort(on: destKey, ticket: original)
        let preSnapWatchedBundles = Set((existingCohort ?? []).compactMap(\.window.bundleID))
        var candidates: ManagedWindowGroup = []
        let assumeLoose: Bool
        if let existingCohort {
            assumeLoose = false
            for entry in existingCohort where entry.window != window {
                guard let frame = await windows.frame(of: entry.window),
                      destDisplay.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) else { continue }
                candidates.append((entry.window, frame))
            }
        } else {
            guard settings.splitSnapRebalanceScope == .everyDisplay else { return nil }
            assumeLoose = true
            let read = await windows.visibleWindowsCounted(
                on: destDisplay.frame, primaryHeight: original.topology.primaryHeight,
                excluding: settings.tilingExcludedBundleIDs, ignoringOcclusionOf: window)
            candidates = read.found.filter { $0.window != window }
        }
        let targetFrame = if let current { current } else { await windows.frame(of: window) ?? goal }
        candidates.insert((window, targetFrame), at: 0)
        guard candidates.count >= 2 else { return nil }

        let limits = GroupTiling.limits(on: destDisplay)
        let minTile = GroupTiling.minimumTileSize(on: destDisplay)
        let allowsOverflow = (destDisplay.profile.groupLayout?.preference ?? .automatic) != .sideBySide
        guard let destGoals = SplitBalancer.rebalanceAfterSnap(
            targetIndex: 0, goal: goal, currentFrames: candidates.map(\.frame), usable: usable,
            gap: destDisplay.profile.gap, portrait: destDisplay.range.isPortrait,
            minimumTileSize: minTile, maxColumns: limits.effectiveColumns, maxRows: limits.effectiveRows,
            allowsOverflowStacking: allowsOverflow, mruOrder: Array(candidates.indices),
            assumeLoose: assumeLoose) else { return nil }

        // Check whether the snapped window left a different tiled display that should also rebalance in the same undo step.
        var sourceInfo: SnapSource?
        if let current,
           let sourceDisplay = displays.displays.display(at: CGPoint(x: current.midX, y: current.midY)),
           sourceDisplay.id.storageKey != destKey, original.topology.contains(sourceDisplay),
           let sourceCohort = splitWatcher.activeManagedCohort(on: sourceDisplay.id.storageKey, ticket: original),
           sourceCohort.contains(where: { $0.window == window }) {
            var survivors: ManagedWindowGroup = []
            for entry in sourceCohort where entry.window != window {
                if let frame = await windows.frame(of: entry.window),
                   sourceDisplay.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                    survivors.append((entry.window, frame))
                }
            }
            if !survivors.isEmpty {
                let srcUsable = GridGeometry.usableFrame(sourceDisplay.visibleFrame, profile: sourceDisplay.profile)
                let floor = GroupTiling.minimumTileSize(on: sourceDisplay)
                if let srcPlan = SplitBalancer.rebalanceAfterClose(
                    survivors: survivors.map(\.frame), closed: [current], usable: srcUsable,
                    gap: sourceDisplay.profile.gap, portrait: sourceDisplay.range.isPortrait),
                   srcPlan.frames.allSatisfy({ $0.width + 2 >= floor.width && $0.height + 2 >= floor.height }) {
                    sourceInfo = (sourceDisplay, survivors, srcPlan.frames)
                }
            }
        }

        let destMoves = zip(candidates, destGoals).map { (window: $0.window, goal: $1) }
        let srcMoves = sourceInfo.map { zip($0.survivors, $0.goals).map { (window: $0.window, goal: $1) } } ?? []
        let allMoves = destMoves + srcMoves
        // The explicit target can be a small manual snap. Only peers moved by rebalancing must meet the floor.
        var peerMinimums = Dictionary(uniqueKeysWithValues: destMoves.indices.dropFirst().map { ($0, minTile) })
        if let sourceInfo {
            let floor = GroupTiling.minimumTileSize(on: sourceInfo.display)
            for index in srcMoves.indices { peerMinimums[destMoves.count + index] = floor }
        }
        let beforeFrames = candidates.map(\.frame) + (sourceInfo?.survivors.map(\.frame) ?? [])

        // Pre-verify every participant is idle and unshifted BEFORE bumping the layout epoch, so a busy/shifted
        // neighbour or rapid double-snap cleanly falls back to standard single-window placement in `CommandExecutor+Placing`.
        guard await windows.canBeginGroupMove(Array(zip(allMoves.map(\.window), beforeFrames))) else {
            return nil
        }

        var relevant: Set<String> = [destKey]
        if let srcKey = sourceInfo?.display.id.storageKey { relevant.insert(srcKey) }
        let destBefore = splitWatcher.snapshotWorkspace(destKey, ticket: original)
        let sourceBefore = sourceInfo.map { splitWatcher.snapshotWorkspace($0.display.id.storageKey, ticket: original) }
        var interrupted = [destBefore] + (sourceBefore.map { [$0] } ?? [])
        guard let next = windows.mutationContext.overridingLayouts(original, on: relevant) else {
            return stopped(original, on: relevant)
        }
        splitWatcher.explicitLayout(on: relevant, ticket: next)

        let result: GroupMoveResult = await WindowMutationScope.$ticket.withValue(next) {
            splitWatcher.beginOwnMove()
            defer { splitWatcher.endOwnMove() }
            return await windows.moveTogetherDetailed(
                allMoves, primaryHeight: next.topology.primaryHeight, duration: model.glideSeconds,
                rollbackDuration: model.rollbackSeconds, gap: sourceInfo == nil ? destDisplay.profile.gap : nil,
                undoingIfRefused: beforeFrames, pinnedIndices: [0], rollbackNeighboursOnly: true,
                minimumTileSizes: peerMinimums)
        }

        if result.outcome == .preflightRefused {
            // If a neighbour shifted in the narrow window after `canBeginGroupMove` while `next` is still current,
            // fall back cleanly to single-window placement under `next` instead of hard-failing or stranding the epoch.
            guard !Task.isCancelled else { return .superseded }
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
        if result.outcome == .cancelled {
            return .superseded
        }

        guard let targetLanded = result.landed.first ?? nil else {
            splitWatcher.resumeInterrupted(interrupted, ticket: next)
            return stopped(next, on: relevant, reason: "Couldn’t move window")
        }
        if result.outcome == .landed {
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
