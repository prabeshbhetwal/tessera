import AppKit

/// Waiting out a mouse button held for as long as it takes, and what is left when a move stopped for one.
extension SplitWatchers {
    /// One for each display, however many joins wait for the button there.
    struct MouseWait {
        let ticket: WindowMutationContext.Ticket
        /// True once the button is up, false when `ticket` no longer holds on the display or a newer wait replaced this one,
        /// nil when nothing should wait.
        let task: Task<Bool?, Never>
    }

    /// True once no button is held. False when every one of `displays` has had a newer command or changed Space since
    /// `ticket`, or the Mac was locked, slept or went to another user: nothing then moves long after the event.
    func mouseReleased(on displays: [String], ticket: WindowMutationContext.Ticket) async -> Bool {
        guard mouseDown() else { return !Task.isCancelled }
        for display in displays where windows.mutationContext.isCurrent(ticket, on: [display], refreshSpaces: true) {
            let released = await mouseWait(on: display, ticket: ticket).value
            guard !Task.isCancelled, let released else { return false }
            if released { return true }
        }
        return false
    }

    func stopMouseWaits() {
        for wait in mouseWaits.values { wait.task.cancel() }
        mouseWaits = [:]
    }

    func handPause(on display: String, ticket: WindowMutationContext.Ticket, gate: DropGate? = nil) -> HandPause {
        HandPause(mouseDown: mouseDown, gate: gate) { [weak self] in await self?.mouseReleased(on: [display], ticket: ticket) ?? false }
    }

    private func mouseWait(on display: String, ticket: WindowMutationContext.Ticket) -> Task<Bool?, Never> {
        let context = windows.mutationContext
        if let wait = mouseWaits[display] {
            if context.isCurrent(wait.ticket, on: [display]) { return wait.task }
            wait.task.cancel()
        }
        let task = Task { [weak self] () -> Bool? in
            // A wait that was cancelled has been replaced or removed already.
            defer { if !Task.isCancelled { self?.mouseWaits[display] = nil } }
            while let self, !attendance.isAway() {
                guard mouseDown() else { return true }
                guard context.isCurrent(ticket, on: [display], refreshSpaces: true) else { return false }
                do { try await Task.sleep(for: .milliseconds(200)) } catch {
                    // `stopMouseWaits` leaves no wait behind; only a newer command's own wait replaces one.
                    return self.mouseWaits[display] == nil ? nil : false
                }
            }
            return nil
        }
        mouseWaits[display] = MouseWait(ticket: ticket, task: task)
        return task
    }

    /// A join stopped for the user's hand. The watch goes on when the group is back where it stood; otherwise the group
    /// is let go, as when the user takes a window out of it.
    func settleGroup(before: ManagedWindowGroup, on display: String, ticket: WindowMutationContext.Ticket) async {
        guard let watcher = watchers[display], !watcher.watched.isEmpty else { return }
        let revision = watcher.revision
        var isBack = true
        for window in watcher.watched {
            guard let frame = await windows.frame(of: window),
                  before.contains(where: { $0.window == window && WindowService.near($0.frame, frame) }) else { isBack = false; break }
        }
        guard !isBack, !Task.isCancelled, watchers[display] === watcher, watcher.revision == revision,
              windows.mutationContext.isCurrent(ticket, on: [display], refreshSpaces: true) else { return }
        relinquish([display], windows: [])
    }
}
