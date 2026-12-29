import AppKit
import TesseraCore

/// The other tiled display a balanced snap took its window from, and where the windows left there go.
typealias SnapSource = (display: DisplayContext, survivors: ManagedWindowGroup, goals: [CGRect])

/// What a balanced snap leaves behind once its windows have landed: the watched groups, the learned split, and a record
/// of both on its undo step.
extension CommandExecutor {
    /// Run under the snap's own ticket, so the watch isn't refused as older than the snap itself. True when Undo took
    /// the snap back first, so its changes were taken back too.
    func settleBalancedSnap(_ result: GroupMoveResult, group: ManagedWindowGroup, display: DisplayContext,
                            before: WorkspaceSnapshot, watchedBundles: Set<String>, source: SnapSource?,
                            sourceBefore: WorkspaceSnapshot?) async -> Bool {
        var changes = UndoStepChanges()
        let finals = Self.landed(group, at: result.landed.prefix(group.count))
        let watched = finals.count == group.count && splitWatcher.watch(finals, display: display)
        if watched { changes.workspaces.append(splitWatcher.change(since: before, members: finals.map(\.window))) }
        if let source, let sourceBefore {
            let left = Self.landed(source.survivors, at: result.landed.dropFirst(group.count))
            if left.count >= 2 { splitWatcher.watch(left, display: source.display) }
            else { splitWatcher.recoveredWorkspace(left, displayKey: source.display.id.storageKey) }
            changes.workspaces.append(splitWatcher.change(since: sourceBefore, members: left.map(\.window)))
        }
        if watched { changes.split = learnFromSnap(finals, on: display) }
        if let batch = result.batch, await !windows.attach(changes, toBatch: batch) {
            takeBack(changes)
            return true
        }
        // Surface `Undo and Don’t Auto-Tile <App>` only if this snap pulled in exactly one previously unwatched app.
        if finals.count == group.count, let marker = result.undoMarker {
            let pulled = finals.dropFirst().filter { entry in
                entry.window.bundleID.map { !watchedBundles.contains($0) } ?? false
            }
            let pulledBundles = Set(pulled.compactMap(\.window.bundleID))
            if pulledBundles.count == 1, let bundleID = pulledBundles.first, let ref = pulled.first?.window {
                recordAutoTile(bundleID: bundleID, appName: HelpEvent.appName(ref), undoMarker: marker)
            }
        }
        return false
    }

    static func landed(_ group: ManagedWindowGroup, at frames: ArraySlice<CGRect?>) -> ManagedWindowGroup {
        zip(group, frames).compactMap { entry, frame in frame.map { (entry.window, $0) } }
    }

    /// Saves the arrangement a snap made as its apps' learned split. Nil when it saved nothing: learning is off, Tile
    /// Evenly's group keeps the split it had, or the arrangement is no split or already the learned one.
    private func learnFromSnap(_ group: ManagedWindowGroup, on display: DisplayContext) -> SplitChange? {
        guard model.settings.splitLearnsFromSnaps else { return nil }
        return learnArrangement(group, on: display, coveringDisplay: true)
    }

    /// Saves how `group` now stands as its apps' split, unless it holds nothing new. `coveringDisplay` refuses one that
    /// leaves space empty.
    func learnArrangement(_ group: ManagedWindowGroup, on display: DisplayContext, coveringDisplay: Bool) -> SplitChange? {
        let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile), gap = display.profile.gap
        let key = SplitKey(group, on: display)
        guard model.settings.learnSplits, !display.id.hasTransientStorageKey, !model.isReplacingSettings, !splitWatcher.noLearn.contains(key),
              case .success(let slots) = SplitLearner.learn(group.map { ($0.window.bundleID, $0.frame) }, usable: usable, gap: gap)
        else { return nil }
        let previous = SplitMemory.lookup(key, in: model.settings.learnedSplits)
        let split = LearnedSplit(key: key, slots: slots, updated: Date(), resizePreferences: previous?.resizePreferences,
                                 gap: gap, usableSize: usable.size)
        guard !coveringDisplay || SplitBalancer.hasFullCoverage(split, usable: usable, gap: gap),
              previous?.following(gap: gap, usable: usable).matches(slots, usable: usable) != true else { return nil }
        let (splits, change) = SplitChange.saving(split, into: model.settings.learnedSplits)
        model.learn(splits)
        return change
    }
}
