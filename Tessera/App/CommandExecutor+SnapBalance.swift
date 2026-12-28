import AppKit
import TesseraCore

/// Snapshot of a learned split written by a balanced snap so `Undo Last Move` can restore the prior split.
struct SnapLearnRecord: Equatable {
    let undoMarker: Int
    let key: SplitKey
    let previous: LearnedSplit?
}

/// Latest auto-tiled app eligible for the dynamic menu bar action (`Undo and Don’t Auto-Tile <App>`).
struct LastAutoTileAction: Equatable {
    let bundleID: String
    let appName: String
    let undoMarker: Int
    let learnedKey: SplitKey?
    let previousSplit: LearnedSplit?
}

extension CommandExecutor {
    /// Returns the active auto-tile action only while its undo marker still matches the latest undoable step
    /// and the app has not already been excluded.
    func activeAutoTileAction() async -> LastAutoTileAction? {
        guard let action = lastAutoTileAction else { return nil }
        guard !model.settings.tilingExcludedBundleIDs.contains(action.bundleID) else {
            lastAutoTileAction = nil
            return nil
        }
        guard await windows.latestUndoMarker == action.undoMarker else {
            lastAutoTileAction = nil
            return nil
        }
        return action
    }

    func recordAutoTile(bundleID: String, appName: String, undoMarker: Int,
                        learnedKey: SplitKey?, previousSplit: LearnedSplit?) {
        guard !model.settings.tilingExcludedBundleIDs.contains(bundleID) else { return }
        lastAutoTileAction = LastAutoTileAction(
            bundleID: bundleID, appName: appName, undoMarker: undoMarker,
            learnedKey: learnedKey, previousSplit: previousSplit)
    }

    /// Reverts any learned split written by the undone step.
    func rollbackSplitLearning(for undoneMarker: Int?) {
        if let record = snapLearnRecord, undoneMarker == nil || record.undoMarker == undoneMarker {
            restoreSavedSplit(key: record.key, previous: record.previous)
            snapLearnRecord = nil
        }
        if let action = lastAutoTileAction, undoneMarker == nil || action.undoMarker == undoneMarker {
            if let key = action.learnedKey { restoreSavedSplit(key: key, previous: action.previousSplit) }
            lastAutoTileAction = nil
        }
    }

    private func restoreSavedSplit(key: SplitKey, previous: LearnedSplit?) {
        guard !model.isReplacingSettings else { return }
        splitWatcher.cancelLearning(on: key.display)
        if let previous {
            model.settings.learnedSplits = SplitMemory.upsert(previous, into: model.settings.learnedSplits)
        } else {
            model.settings.learnedSplits = SplitMemory.forget(key, in: model.settings.learnedSplits)
        }
    }

    /// Executes `Command.undoAndSkipAutoTile`: undoes the move, restores any altered split, and skips auto-tiling `bundleID`.
    func undoAndSkipAutoTile(bundleID: String, appName: String?, expectedMarker: Int?) async throws(Failure) -> CommandResult {
        try requireSettingsEditable()
        let action = lastAutoTileAction?.bundleID == bundleID ? lastAutoTileAction : nil
        try await undoLast(expectedMarker: expectedMarker)
        if let key = action?.learnedKey { restoreSavedSplit(key: key, previous: action?.previousSplit) }
        lastAutoTileAction = nil
        if !model.settings.autoTileExcludedBundleIDs.contains(bundleID) {
            model.settings.autoTileExcludedBundleIDs.append(bundleID)
        }
        splitWatcher.excludeFromAutoTiling(bundleID)
        let resolvedName = appName ?? ExcludedAppsPane.name(for: bundleID)
        return CommandResult(ok: true, message: "Undone · \(resolvedName) won’t be auto-tiled")
    }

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
            guard let next = windows.mutationContext.overridingLayouts(original, on: relevant) else {
                return .failed(WindowService.changedMessage)
            }
            splitWatcher.explicitLayout(on: relevant, ticket: next)
            splitWatcher.pauseForFocus(on: destKey, ticket: next)
            return await WindowMutationScope.$ticket.withValue(next) {
                splitWatcher.beginOwnMove()
                defer { splitWatcher.endOwnMove() }
                return await windows.apply(goal, to: window, primaryHeight: next.topology.primaryHeight,
                                           crossingDisplays: false, duration: model.glideSeconds, batch: nil,
                                           destinationKey: destinationKey)
            }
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
        var sourceInfo: (display: DisplayContext, survivors: ManagedWindowGroup, goals: [CGRect])?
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
        guard let next = windows.mutationContext.overridingLayouts(original, on: relevant) else {
            return .failed(WindowService.changedMessage)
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
            guard !Task.isCancelled, windows.mutationContext.isCurrent(next, on: relevant, refreshSpaces: true) else {
                return .superseded
            }
            let overrides = splitWatcher.manualOverrides(window, goal: goal, ticket: next)
            let extra = overrides.subtracting(relevant)
            var fallbackTicket = next
            if !extra.isEmpty {
                guard let expanded = windows.mutationContext.overridingLayouts(next, on: extra) else {
                    return .failed(WindowService.changedMessage)
                }
                fallbackTicket = expanded
                splitWatcher.explicitLayout(on: extra, ticket: expanded)
            }
            if !overrides.isEmpty { splitWatcher.relinquish(overrides, windows: [window]) }
            return await WindowMutationScope.$ticket.withValue(fallbackTicket) {
                splitWatcher.beginOwnMove()
                defer { splitWatcher.endOwnMove() }
                return await windows.apply(goal, to: window, primaryHeight: fallbackTicket.topology.primaryHeight,
                                           crossingDisplays: false, duration: model.glideSeconds, batch: nil,
                                           destinationKey: destinationKey)
            }
        }
        if result.outcome == .cancelled {
            return .superseded
        }

        guard let targetLanded = result.landed.first ?? nil else {
            return .failed("Couldn’t move window")
        }
        snapFollowers = SnapFollowers(allMoves, before: beforeFrames, result: result)
        if result.outcome == .landed {
            let destFinals: ManagedWindowGroup = zip(candidates, result.landed.prefix(candidates.count)).compactMap { entry, frame in
                frame.map { (entry.window, $0) }
            }
            if destFinals.count == candidates.count {
                splitWatcher.watch(destFinals, display: destDisplay)
                var savedKey: SplitKey?
                var savedPrevious: LearnedSplit?
                if settings.splitLearnsFromSnaps, !model.isReplacingSettings,
                   case .success(let slots) = SplitLearner.learn(destFinals.map { ($0.window.bundleID, $0.frame) },
                                                                 usable: usable, gap: destDisplay.profile.gap) {
                    let key = SplitKey(destFinals, on: destDisplay)
                    let split = LearnedSplit(key: key, slots: slots, updated: Date())
                    if SplitBalancer.hasFullCoverage(split, usable: usable, gap: destDisplay.profile.gap) {
                        let previous = SplitMemory.lookup(key, in: model.settings.learnedSplits)
                        if previous?.matches(slots, usable: usable) != true {
                            model.settings.learnedSplits = SplitMemory.upsert(split, into: model.settings.learnedSplits)
                            savedKey = key
                            savedPrevious = previous
                            if let marker = result.undoMarker {
                                snapLearnRecord = SnapLearnRecord(undoMarker: marker, key: key, previous: previous)
                            }
                        }
                    }
                }
                // Surface `Undo and Don’t Auto-Tile <App>` only if this snap pulled in exactly one previously unwatched app.
                if let marker = result.undoMarker {
                    let pulled = destFinals.dropFirst().filter { entry in
                        entry.window.bundleID.map { !preSnapWatchedBundles.contains($0) } ?? false
                    }
                    let pulledBundles = Set(pulled.compactMap(\.window.bundleID))
                    if pulledBundles.count == 1, let bundleID = pulledBundles.first, let ref = pulled.first?.window {
                        recordAutoTile(bundleID: bundleID, appName: HelpEvent.appName(ref), undoMarker: marker,
                                       learnedKey: savedKey, previousSplit: savedPrevious)
                    }
                }
            }
            if let sourceInfo {
                let srcLanded = result.landed.dropFirst(candidates.count)
                let srcFinals: ManagedWindowGroup = zip(sourceInfo.survivors, srcLanded).compactMap { entry, frame in
                    frame.map { (entry.window, $0) }
                }
                if srcFinals.count >= 2 {
                    splitWatcher.watch(srcFinals, display: sourceInfo.display)
                } else {
                    splitWatcher.recoveredWorkspace(srcFinals, displayKey: sourceInfo.display.id.storageKey)
                }
            }
        }
        return CommandExecutor.sameFrame(targetLanded, goal) ? .applied(targetLanded) : .constrained(targetLanded)
    }

    private func destinationDisplay(destinationKey: String?, goal: CGRect) -> DisplayContext? {
        if let destinationKey, let match = displays.displays.first(where: { $0.id.storageKey == destinationKey }) {
            return match
        }
        return displays.displays.display(at: CGPoint(x: goal.midX, y: goal.midY))
    }
}
