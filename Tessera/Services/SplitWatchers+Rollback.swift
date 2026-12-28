import AppKit
import TesseraCore

/// Giving a display's tiled group back: after Undo takes back the command that changed it, or after a refused move.
extension SplitWatchers {
    func snapshotWorkspace(_ display: String, ticket: WindowMutationContext.Ticket) -> WorkspaceSnapshot {
        let key = workspaceKey(display, ticket: ticket)
        var record = workspaceStore[key]
        // The watch knows where hand adjustments have left the group since it was recorded.
        if let settled = watchers[display]?.settledGroup.group, let group = record?.group,
           Self.sameWindows(settled.map(\.window), group.map(\.window)) { record?.group = settled }
        return WorkspaceSnapshot(key: key, record: record, learning: learning(on: display),
                                 recovering: pendingFills[display] != nil || pendingResumes[display] != nil)
    }

    /// What a command that has just finished did to `before`'s display, leaving `members` watched there.
    func change(since before: WorkspaceSnapshot, members: [WindowRef]) -> WorkspaceChange {
        WorkspaceChange(before: before, members: members, learning: learning(on: before.key.display))
    }

    private func learning(on display: String) -> LearningState {
        LearningState(noLearn: noLearn.filter { $0.display == display }, choices: learningChoices.filter { $0.key.display == display })
    }

    /// Puts back the group, watch and reserved slots `change` replaced, unless something newer has changed them since.
    /// A recovery that was under way stays off: Undo supersedes it (see `undoSupersedesRecovery`).
    func putBack(_ change: WorkspaceChange) {
        let before = change.before, display = before.key.display
        guard Self.sameWindows(workspaceStore[before.key]?.group.map(\.window) ?? [], change.members) else { return }
        restoreLearning(change)
        var record = before.record
        record?.recoveryPending = false
        record?.recovery = nil
        record?.retryAfter = nil
        workspaceStore[before.key] = record
        let ticket = windows.mutationContext.capture()
        guard workspaceKey(display, ticket: ticket) == before.key else { return }
        // Watched at once: a window Undo put back over the group would keep a re-arm from recognising it.
        guard let record, record.group.count > 1, !before.recovering, before.record?.recoveryPending == false,
              let context = displays.displays.first(where: { $0.id.storageKey == display }),
              WindowMutationScope.$ticket.withValue(ticket, operation: {
                  watch(record.project(record.group, into: ticket.topology), display: context)
              }) else {
            watchers[display]?.stop()
            return
        }
    }

    /// Puts back whether the display's groups learn, and who chose that, wherever nobody has chosen since `change`.
    func restoreLearning(_ change: WorkspaceChange) {
        let before = change.before.learning, after = change.learning
        for group in before.noLearn.union(after.noLearn).union(before.choices.keys).union(after.choices.keys)
        where noLearn.contains(group) == after.noLearn.contains(group) && learningChoices[group] == after.choices[group] {
            if before.noLearn.contains(group) { noLearn.insert(group) } else { noLearn.remove(group) }
            learningChoices[group] = before.choices[group]
        }
    }

    /// A Tile that moved nothing leaves no undo step. If it also chose what was already chosen, it isn't a newer choice:
    /// undoing the Tile before it still takes that one back.
    func forgetRepeatedChoice(_ change: WorkspaceChange) {
        if change.before.learning.noLearn == change.learning.noLearn { restoreLearning(change) }
    }

    /// A refused move changed nothing, so the recovery and focus pause it interrupted carry on. Displays a newer
    /// command has taken since `ticket` stay its own.
    func resumeInterrupted(_ snapshots: [WorkspaceSnapshot], ticket: WindowMutationContext.Ticket) {
        for before in snapshots where windows.mutationContext.isCurrent(ticket, on: [before.key.display], refreshSpaces: true) {
            guard let old = before.record, workspaceStore[before.key] != nil else { continue }
            workspaceStore[before.key]?.recoveryPending = old.recoveryPending
            workspaceStore[before.key]?.recovery = old.recovery
            workspaceStore[before.key]?.retryAfter = old.retryAfter
            workspaceStore.setFocusPaused(old.focusPaused, at: before.key)
            if before.recovering || old.recoveryPending { resumeWorkspace(before.key) }
        }
    }

    private static func sameWindows(_ a: [WindowRef], _ b: [WindowRef]) -> Bool {
        a.count == b.count && a.allSatisfy(b.contains)
    }
}
