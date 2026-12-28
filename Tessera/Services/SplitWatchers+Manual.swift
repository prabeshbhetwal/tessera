import AppKit
import TesseraCore

extension SplitWatchers {
    /// How long a fill waits for the mouse before it is left to a later retry.
    static var mouseWaitLimit: Duration = .seconds(10)

    /// Joins, fills and startup move nothing under a held mouse button: they wait here, then look afresh. False when
    /// cancelled meanwhile, or still held at `deadline`; without one they wait for as long as it takes.
    func mouseReleased(by deadline: ContinuousClock.Instant? = nil) async -> Bool {
        while mouseDown() {
            if let deadline, .now >= deadline { return false }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
        return !Task.isCancelled
    }

    func manualOverrides(_ window: WindowRef, goal: CGRect, ticket: WindowMutationContext.Ticket) -> Set<String> {
        var result: Set<String> = []
        for display in displays.displays where ticket.topology.contains(display) {
            let key = workspaceKey(display.id.storageKey, ticket: ticket)
            guard let record = workspaceStore[key], !record.members.isEmpty else { continue }
            let group = record.frames(in: ticket.topology)
            let member = group.contains { sameIdentity($0.window, window) }
            let destination = display.frame.contains(CGPoint(x: goal.midX, y: goal.midY))
            if member, !destination { result.insert(key.display); continue }
            guard destination else { continue }
            let candidate = group.filter { !sameIdentity($0.window, window) } + [(window: window, frame: goal)]
            let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
            if case .failure = SplitLearner.learn(candidate.map { ($0.window.bundleID, $0.frame) }, usable: usable, gap: display.profile.gap) {
                result.insert(key.display)
            }
        }
        return result
    }

    func relinquish(_ displays: Set<String>, windows: [WindowRef]) {
        for display in displays {
            pendingFills[display]?.cancel(); pendingFills[display] = nil
            fillIDs[display] = nil; fillGroups[display] = nil
            pendingResumes[display]?.cancel(); pendingResumes[display] = nil; resumeIDs[display] = nil
            watchers[display]?.stop()
            if let key = activeWorkspaceKeys[display] { workspaceStore.remove(key) }
        }
        // An all-Desktops window is the same physical window in each record; its manual override invalidates them too.
        let active = currentWorkspaceKeys()
        for (key, record) in workspaceStore.records where !active.contains(key) && record.members.contains(where: { entry in
            windows.contains { sameIdentity(entry.window, $0) }
        }) { workspaceStore.remove(key) }
        noLearn = noLearn.filter { !displays.contains($0.display) }
    }

    /// Returns the active watched (or focus-paused) cohort on `displayKey`, filtered for tiling exclusions.
    func activeManagedCohort(on displayKey: String, ticket: WindowMutationContext.Ticket) -> ManagedWindowGroup? {
        let excluded = model.settings.tilingExcludedBundleIDs
        if let watcher = watchers[displayKey], !watcher.watched.isEmpty {
            let group = watcher.settledGroup.group.filter { !($0.window.bundleID.map(excluded.contains) ?? false) }
            if !group.isEmpty { return group }
        }
        let key = activeWorkspaceKeys[displayKey] ?? workspaceKey(displayKey, ticket: ticket)
        if let record = workspaceStore[key], !record.group.isEmpty {
            let group = record.project(record.group, into: ticket.topology)
                .filter { !($0.window.bundleID.map(excluded.contains) ?? false) }
            if !group.isEmpty { return group }
        }
        return nil
    }

    /// Marks the active tiled group on `displayKey` as paused behind a focus move (`Maximize` / `Center`) so
    /// re-arming does not treat covered peers as closed while retaining the cohort for snap-back or Undo.
    func pauseForFocus(on displayKey: String, ticket: WindowMutationContext.Ticket) {
        let key = activeWorkspaceKeys[displayKey] ?? workspaceKey(displayKey, ticket: ticket)
        guard workspaceStore[key] != nil else { return }
        workspaceStore.setFocusPaused(true, at: key)
        watchers[displayKey]?.cancelAdjustment()
    }

    /// Clears pending joins, reopen contexts and active watchers referencing `bundleID` after excluding it from auto-tiling.
    func excludeFromAutoTiling(_ bundleID: String) {
        for (pid, task) in pendingJoins {
            if NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundleID {
                task.cancel()
                pendingJoins[pid] = nil
                pendingJoinIDs[pid] = nil
                pendingReopenChecks[pid] = nil
                pendingStaleNewWindows[pid] = nil
                supersededNewWindows[pid] = nil
                firstWindowLooks.remove(pid)
                launchLooks.remove(pid)
                lookOrigins[pid] = nil
                pendingNewWindows[pid] = nil
            }
        }
        for (key, record) in workspaceStore.records {
            if record.closedOutOf[bundleID] != nil {
                var updated = record
                updated.closedOutOf[bundleID] = nil
                workspaceStore[key] = updated
            }
            if record.members.contains(where: { $0.window.bundleID == bundleID }) {
                watchers[key.display]?.stop()
            }
        }
        for (display, watcher) in watchers where watcher.watched.contains(where: { $0.bundleID == bundleID }) {
            watcher.stop()
            if let key = activeWorkspaceKeys[display] { workspaceStore.remove(key) }
        }
        armSoon()
    }

    private func sameIdentity(_ a: WindowRef, _ b: WindowRef) -> Bool {
        a == b || (a.pid == b.pid && a.windowID != nil && a.windowID == b.windowID)
    }
}
