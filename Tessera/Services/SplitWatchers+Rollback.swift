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
        return WorkspaceSnapshot(key: key, record: record,
                                 recovering: pendingFills[display] != nil || pendingResumes[display] != nil)
    }

    /// What a command that has just finished did to `before`'s display, leaving `members` watched there. `learning` is
    /// what it recorded with `recordLearning`; a command that changes none, like a snap, passes nothing.
    func change(since before: WorkspaceSnapshot, members: [WindowRef], learning: LearningEdits? = nil) -> WorkspaceChange {
        WorkspaceChange(before: before, members: members, learning: learning?.all ?? [])
    }

    /// Adds what `body` changes about which of the display's groups learn to `edits`.
    func recordLearning(on display: String, in edits: LearningEdits, _ body: () -> Void) {
        let before = learning(on: display)
        body()
        edits.add(LearningEdit(before: before, after: learning(on: display)))
    }

    func relinquish(_ display: String, windows: [WindowRef], recording edits: LearningEdits) {
        recordLearning(on: display, in: edits) { relinquish([display], windows: windows) }
    }

    private func learning(on display: String) -> LearningState {
        LearningState(noLearn: noLearn.filter { $0.display == display }, choices: learningChoices.filter { $0.key.display == display })
    }

    /// Puts back the group, watch and reserved slots `change` replaced, unless something newer has changed them since.
    /// A recovery that was under way stays off: Undo supersedes it (see `undoSupersedesRecovery`). False when it left the
    /// group alone.
    @discardableResult func putBack(_ change: WorkspaceChange) -> Bool {
        let before = change.before, display = before.key.display
        guard Self.sameWindows(workspaceStore[before.key]?.group.map(\.window) ?? [], change.members) else { return false }
        restoreLearning(change)
        var record = before.record
        record?.obstructedClose = nil
        record?.recoveryPending = false
        workspaceStore[before.key] = record
        // Letting the group go also stopped watching the windows minimised out of it.
        for entry in record?.restores ?? [] where !entry.restored && !minimisedWindows.isWatching(entry.window) {
            minimisedWindows.add(entry.window, others: entry.others, displayKey: display)
        }
        let ticket = windows.mutationContext.capture()
        guard workspaceKey(display, ticket: ticket) == before.key else { return true }
        // Watched at once: a window Undo put back over the group would keep a re-arm from recognising it.
        guard let record, record.group.count > 1, !before.recovering, before.record?.recoveryPending == false,
              let context = displays.displays.first(where: { $0.id.storageKey == display }),
              WindowMutationScope.$ticket.withValue(ticket, operation: {
                  watch(record.project(record.group, into: ticket.topology), display: context)
              }) else {
            watchers[display]?.stop()
            return true
        }
        return true
    }

    /// Puts back whether the display's groups learn, and who chose that, wherever nobody has chosen since `change`.
    func restoreLearning(_ change: WorkspaceChange) {
        for edit in change.learning.reversed() { takeBack(edit) }
    }

    private func takeBack(_ edit: LearningEdit) {
        let before = edit.before, after = edit.after
        for group in before.noLearn.union(after.noLearn).union(before.choices.keys).union(after.choices.keys)
        where noLearn.contains(group) == after.noLearn.contains(group) && learningChoices[group] == after.choices[group] {
            let learns = !before.noLearn.contains(group)
            if learns { noLearn.remove(group) } else { noLearn.insert(group) }
            learningChoices[group] = before.choices[group]
            if let observer = soloObservers[group.display], observer.key == group, observer.learns != learns {
                observer.cancelAdjustment()
                observer.learns = learns
            }
        }
    }

    /// A Tile that moved nothing leaves no undo step. If it also chose what was already chosen, it isn't a newer choice:
    /// undoing the Tile before it still takes that one back.
    func forgetRepeatedChoice(_ change: WorkspaceChange) {
        if let edit = change.learning.last, edit.before.noLearn == edit.after.noLearn { takeBack(edit) }
    }

    /// A refused move changed nothing, so the recovery and focus pause it interrupted carry on. Displays a newer
    /// command has taken since `ticket` stay its own.
    func resumeInterrupted(_ snapshots: [WorkspaceSnapshot], ticket: WindowMutationContext.Ticket) {
        for before in snapshots where windows.mutationContext.isCurrent(ticket, on: [before.key.display], refreshSpaces: true) {
            guard let old = before.record, workspaceStore[before.key] != nil else { continue }
            workspaceStore[before.key]?.recoveryPending = old.recoveryPending
            workspaceStore[before.key]?.recovery = old.recovery
            workspaceStore[before.key]?.retryAfter = old.retryAfter
            workspaceStore[before.key]?.survivors = old.survivors
            if var close = old.obstructedClose, close.expires > .now, close.ticket.topology == ticket.topology,
               let current = workspaceStore[before.key], Self.sameWindows(old.group.map(\.window), current.group.map(\.window)) {
                close.ticket = ticket
                workspaceStore[before.key]?.obstructedClose = close
            }
            workspaceStore.setFocusPaused(old.focusPaused, at: before.key)
            if before.recovering || old.recoveryPending { resumeWorkspace(before.key) }
        }
    }

    private static func sameWindows(_ a: [WindowRef], _ b: [WindowRef]) -> Bool {
        a.count == b.count && a.allSatisfy(b.contains)
    }
}
