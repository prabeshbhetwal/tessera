import TesseraCore

extension SplitWatchers {
    /// `putBack`, and the change that does the reverse. Nil when something newer has changed the group, so it was left alone.
    func reverse(_ change: WorkspaceChange) -> WorkspaceChange? {
        let key = change.before.key, now = snapshotWorkspace(key.display, ticket: windows.mutationContext.capture())
        // Another Space may be on the display by now.
        let before = now.key == key ? now : WorkspaceSnapshot(key: key, record: workspaceStore[key], recovering: false)
        guard putBack(change) else { return nil }
        // A Redo that lets a group go again also stops waiting for the windows minimised out of it.
        let waiting = change.before.record?.restores.map(\.window) ?? []
        for entry in before.record?.restores ?? [] where !waiting.contains(entry.window) { minimisedWindows.forget(window: entry.window) }
        return WorkspaceChange(before: before, members: change.before.record?.group.map(\.window) ?? [],
                               learning: change.learning.reversed().map { LearningEdit(before: $0.after, after: $0.before) })
    }
}
