import AppKit
import TesseraCore

extension SplitWatchers {
    /// A confirmed close from a packed layout. An unexpected window was visible at the time.
    /// Let the survivors be watched and newcomers join normally while we wait for it to go.
    struct ObstructedClose {
        var ticket: WindowMutationContext.Ticket
        let survivors: ManagedWindowGroup
        let departed: ManagedWindowGroup
        let blockers: [CGWindowID: CGRect]
        let recovery: SplitWorkspaceStore.Recovery
        // Comparable to the ordinary fill's three runs of looks and two delayed retries.
        var expires: ContinuousClock.Instant

        func unchanged(_ entries: ManagedWindowGroup) -> Bool {
            entries.allSatisfy { entry in
                survivors.contains { $0.window == entry.window && WindowService.near($0.frame, entry.frame) }
            }
        }
    }

    private func blockingFrames(_ group: ManagedWindowGroup) -> [CGWindowID: CGRect] {
        group.reduce(into: [:]) { frames, entry in
            if let id = entry.window.windowID { frames[id] = entry.frame }
        }
    }

    func waitForClearSpace(_ left: ManagedWindowGroup, departed: ManagedWindowGroup, blockers: ManagedWindowGroup,
                           display: DisplayContext, origin: SplitWorkspaceStore.Key,
                           ticket: WindowMutationContext.Ticket, minimised: Bool) -> FillOutcome {
        let frames = blockingFrames(blockers)
        let record = workspaceStore[origin]
        let recovery = record?.recovery ?? .init(group: left + departed, topology: ticket.topology, baselineAt: .now,
                                                minimised: minimised, background: record?.backgroundWindows ?? [:])
        let deadline = recovery.obstructionDeadline ?? .now + .seconds(40)
        let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
        guard deadline > .now, !frames.isEmpty, frames.count == blockers.count, workspaceStore[origin]?.reserved.isEmpty == true,
              LearnedSplit.coverage(of: recovery.frames(in: ticket.topology).map(\.frame), in: usable, gap: display.profile.gap)
                >= SplitBalancer.fullCoverageThreshold else {
            return abandonRecovery(left, leaving: departed.map(\.window), on: display, origin: origin,
                                   revision: workspaceStore[origin]?.revision, because: .obstructed)
        }
        recoveredWorkspace(left, displayKey: origin.display)
        if left.count > 1 { watch(left, display: display) } else { watchers[origin.display]?.stop() }
        workspaceStore[origin]?.obstructedClose = ObstructedClose(
            ticket: ticket, survivors: left, departed: departed, blockers: frames, recovery: recovery, expires: deadline)
        ensureLifecycleTimer()
        lifecycleLog.notice("Close waiting for clear space: \(frames.count) other windows, \(left.count) survivors")
        if recovery.obstructionDeadline == nil { explainGap(.obstructed, on: display) }
        return .suspended
    }

    /// A stale Space, a newer layout, a hand adjustment or a reservation ends the wait.
    func obstructedClose(at origin: SplitWorkspaceStore.Key) -> ObstructedClose? {
        guard let record = workspaceStore[origin], let close = record.obstructedClose else { return nil }
        let context = windows.mutationContext
        if !context.isCurrent(close.ticket, on: [origin.display], refreshSpaces: true) {
            // A sampling task may still own the topology reader. Defer this check until it
            // finishes. Only a confirmed change of display, Space or layout cancels a wait.
            let now = context.snapshot()
            if close.ticket.topologyVersion != now.topologyVersion ||
                close.ticket.workspaceVersions[origin.display, default: 0] != now.workspaceVersions[origin.display, default: 0] {
                workspaceStore[origin]?.obstructedClose = nil
            }
            return nil
        }
        guard close.expires > .now, !model.isTilingPaused, model.settings.learnSplits, model.settings.splitFillsClosedGap,
              !record.focusPaused, record.reserved.isEmpty, record.recovery == nil else {
            workspaceStore[origin]?.obstructedClose = nil
            return nil
        }
        return close
    }

    /// Reuse the regular WindowServer sample. An unchanged obstruction costs no AX calls.
    func checkObstructions(rows: [[String: Any]]) {
        for key in activeWorkspaceKeys.values {
            guard let close = obstructedClose(at: key),
                  pendingFills[key.display] == nil, pendingResumes[key.display] == nil, !mouseDown() else { continue }
            var unchanged = 0
            for row in rows {
                guard let id = row[kCGWindowNumber as String] as? CGWindowID, let old = close.blockers[id],
                      let dict = row[kCGWindowBounds as String] as? NSDictionary,
                      let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary),
                      WindowInspection.mayBeVisible(row, bounds: bounds) else { continue }
                let frame = CoordinateSpace.fromAX(bounds, primaryHeight: close.ticket.topology.primaryHeight)
                if WindowService.near(frame, old) { unchanged += 1 }
            }
            guard unchanged < close.blockers.count else { continue }
            armSoon(after: .zero)
            return
        }
    }

    /// A complete read must show exactly the old survivors in their old places. The ordinary fill
    /// then rechecks the departure, eligibility, blockers and frames immediately before moving.
    func resumeIfClear(_ found: ManagedWindowGroup, at origin: SplitWorkspaceStore.Key, completeRead: Bool) -> Bool {
        guard let close = obstructedClose(at: origin) else { return false }
        let members = found.filter { entry in close.survivors.contains { $0.window == entry.window } }
        guard close.unchanged(members),
              !found.contains(where: { entry in close.departed.contains { $0.window == entry.window } }) else {
            workspaceStore[origin]?.obstructedClose = nil
            return false
        }
        guard members.count == close.survivors.count else { return false }
        guard completeRead, !mouseDown() else { return true }
        let blockers = blockingWindows(in: found, group: members, departed: close.departed, background: close.recovery.background)
        // A blocker may have moved clear of just the tiles involved. Only the full
        // planner knows their new paths and whether the whole move is safe.
        guard blockers.isEmpty || blockingFrames(blockers) != close.blockers else { return true }
        lifecycleLog.notice("Close reconsidered after the obstruction changed")
        fillSoon(members, displayKey: origin.display, minimised: close.recovery.minimised, origin: origin)
        return true
    }
}
