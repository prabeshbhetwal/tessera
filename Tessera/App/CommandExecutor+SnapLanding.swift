import AppKit
import TesseraCore

/// The other tiled display a balanced snap took its window from, and where the windows left there go.
struct SnapSource {
    let display: DisplayContext
    let survivors: ManagedWindowGroup
    let reserved: [CGRect]
    /// Empty when it is safe to update membership only. No source frames are written then.
    var goals: [CGRect]
}

/// What a balanced snap leaves behind once its windows have landed: the watched groups, the learned split, and a record
/// of both on its undo step.
extension CommandExecutor {
    /// Run under the snap's own ticket, so the watch isn't refused as older than the snap itself. True when Undo took
    /// the snap back first, so its changes were taken back too.
    func settleBalancedSnap(_ result: GroupMoveResult, group: ManagedWindowGroup, display: DisplayContext,
                            before: WorkspaceSnapshot, watchedBundles: Set<String>, source: SnapSource?,
                            sourceBefore: WorkspaceSnapshot?) async -> Bool {
        // A peer may have moved or refused the rollback. Keep its last known
        // position only when it cannot be read, and never issue a corrective write here.
        var remaining = source?.survivors ?? []
        if let source, source.goals.isEmpty || result.outcome == .unfitted {
            for i in remaining.indices {
                if let frame = await windows.frame(of: remaining[i].window) { remaining[i].frame = frame }
            }
        } else {
            remaining = Self.landed(remaining, at: result.landed.dropFirst(group.count))
        }
        // A newer command can take just one display during the reads above. Publish
        // each group only where this snap still owns the layout.
        guard let ticket = WindowMutationScope.ticket else { return true }
        let context = windows.mutationContext
        let destinationCurrent = context.isCurrent(ticket, on: [before.key.display], refreshSpaces: true)
        let sourceCurrent = sourceBefore.map { context.isCurrent(ticket, on: [$0.key.display]) } == true
        guard destinationCurrent || sourceCurrent else { return true }
        var changes = UndoStepChanges()
        let finals = Self.landed(group, at: result.landed.prefix(group.count))
        let watched = destinationCurrent && settleDestination(finals, complete: finals.count == group.count,
                                                             display: display, before: before, ticket: ticket, changes: &changes)
        if sourceCurrent, let source, let sourceBefore, let target = group.first?.window {
            settleSource(source, remaining: remaining, target: target, before: sourceBefore, ticket: ticket, changes: &changes)
        }
        if watched { changes.split = learnFromSnap(finals, on: display) }
        if let batch = result.batch, await !windows.attach(changes, toBatch: batch) {
            takeBack(changes)
            return true
        }
        // Surface `Undo and Don’t Auto-Tile <App>` only if this snap pulled in exactly one previously unwatched app.
        if watched, let marker = result.undoMarker {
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

    /// Only a manual target can take a reserved slot. Release it after the landing,
    /// together with its restore observation, so Undo can put both back.
    private func settleDestination(_ finals: ManagedWindowGroup, complete: Bool, display: DisplayContext,
                                   before: WorkspaceSnapshot, ticket: WindowMutationContext.Ticket,
                                   changes: inout UndoStepChanges) -> Bool {
        guard let target = finals.first else { return false }
        let key = before.key, store = splitWatcher.workspaceStore
        let slots = store[key].map { $0.project($0.reserved, into: ticket.topology) } ?? []
        let taken = slots.filter { !GroupTiling.keepsClear([target.frame], of: [$0.frame]) }.map(\.window)
        if !taken.isEmpty {
            store.consumeJoin(taken, replacing: [], at: key)
            for window in taken { splitWatcher.minimisedWindows.forget(window: window) }
        }
        if complete, finals.count > 1, splitWatcher.watch(finals, display: display) {
            changes.workspaces.append(splitWatcher.change(since: before, members: finals.map(\.window)))
            return true
        }
        // The target landed on its own. Don't keep watching the old arrangement
        // through a window that covers it, or lose unrelated reserved slots.
        guard let record = store[key] else { return false }
        let edits = LearningEdits()
        if splitWatcher.manualOverrides(target.window, goal: target.frame, ticket: ticket).contains(key.display) {
            if record.reserved.isEmpty {
                splitWatcher.relinquish(key.display, windows: [target.window], recording: edits)
            } else {
                splitWatcher.watchers[key.display]?.stop()
                splitWatcher.recoveredWorkspace([], displayKey: key.display)
            }
        } else if record.group.contains(where: { $0.window == target.window }) {
            let group = SplitWatchers.placing(record.project(record.group, into: ticket.topology), as: [target])
            if group.count > 1 { splitWatcher.watch(group, display: display) }
            else { splitWatcher.recoveredWorkspace(group, displayKey: key.display) }
        } else if taken.isEmpty { return false }
        changes.workspaces.append(splitWatcher.change(since: before, members: store[key]?.group.map(\.window) ?? [], learning: edits))
        return false
    }

    private func settleSource(_ source: SnapSource, remaining: ManagedWindowGroup, target: WindowRef,
                              before: WorkspaceSnapshot, ticket: WindowMutationContext.Ticket, changes: inout UndoStepChanges) {
        let left = remaining.filter { source.display.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
        if left.count >= 2 {
            guard splitWatcher.watch(left, display: source.display) else { return }
        } else {
            splitWatcher.watchers[before.key.display]?.stop()
            splitWatcher.recoveredWorkspace(left, displayKey: before.key.display)
        }
        var snapshot = before
        if source.goals.isEmpty, var record = before.record, record.topology == ticket.topology {
            // No peer was written. Keep any independent moves in the undo baseline too.
            let stayed = left.map(\.window)
            record.group = SplitWatchers.placing(record.group.filter { $0.window == target || stayed.contains($0.window) }, as: left)
            snapshot = WorkspaceSnapshot(key: before.key, record: record, recovering: before.recovering)
        }
        changes.workspaces.append(splitWatcher.change(since: snapshot, members: left.map(\.window)))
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
        guard !model.isReplacingSettings, !splitWatcher.noLearn.contains(key),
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
