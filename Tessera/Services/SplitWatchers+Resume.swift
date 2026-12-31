import AppKit
import TesseraCore

extension SplitWatchers {
    /// Capture the old stack before changing membership. When a panel interrupted a partial
    /// move, the original frames are for planning and the live ones for spotting hand moves.
    func prepareRecovery(_ group: ManagedWindowGroup, at origin: SplitWorkspaceStore.Key, topology: WindowTopology,
                         baselineAt: ContinuousClock.Instant, minimised: Bool, retrying: Bool) -> ManagedWindowGroup {
        let record = workspaceStore[origin]
        let blocked = obstructedClose(at: origin).flatMap {
            $0.survivors.count == group.count && $0.unchanged(group) ? $0 : nil
        }
        let prior = blocked?.recovery ?? record?.recovery
        let reserved = record.map { $0.project($0.reserved, into: topology) } ?? []
        var merged = group
        for entry in reserved + (prior?.frames(in: topology) ?? []) where !merged.contains(where: { $0.window == entry.window }) {
            merged.append(entry)
        }
        let retry = prior.flatMap { prior in
            (retrying || blocked != nil) && prior.topology == topology && prior.group.count == merged.count
                && prior.group.allSatisfy({ entry in merged.contains { $0.window == entry.window } }) ? prior : nil
        }
        if let retry, retry.batch != nil { merged = Self.placing(merged, as: retry.group) }
        if !retrying { stoppedFills[origin] = nil }
        workspaceStore.remember(merged, at: origin, topology: topology, baselineAt: baselineAt, retainingReservations: true)
        workspaceStore[origin]?.obstructedClose = nil
        if retry == nil { workspaceStore[origin]?.recoveryRetries = 0 }
        workspaceStore[origin]?.recoveryPending = true
        workspaceStore[origin]?.recovery = .init(group: merged, topology: topology, baselineAt: baselineAt,
                                                minimised: minimised, batch: retry?.batch,
                                                background: retry?.background ?? record?.backgroundWindows ?? [:],
                                                obstructionDeadline: blocked?.expires ?? retry?.obstructionDeadline)
        if let blocked { workspaceStore[origin]?.survivors = (blocked.survivors, topology) }
        else if !retrying { workspaceStore[origin]?.survivors = nil }
        workspaceStore[origin]?.pendingMinimised = minimised
        return merged
    }

    /// Two delayed retries complement each recovery's bounded AX polling. Persistent refusals wait for a new event.
    func retryPendingRecoveries() {
        guard !mouseDown() else { return }
        for key in currentWorkspaceKeys() {
            guard let record = workspaceStore[key], record.recoveryPending, record.recoveryRetries < Self.recoveryRetryLimit,
                  let due = record.retryAfter, due <= .now,
                  pendingFills[key.display] == nil, pendingResumes[key.display] == nil else { continue }
            workspaceStore[key]?.recoveryRetries += 1
            workspaceStore[key]?.retryAfter = nil
            resumeWorkspace(key)
        }
    }

    func resumeWorkspace(_ origin: SplitWorkspaceStore.Key) {
        guard model.settings.learnSplits, workspaceStore[origin] != nil, pendingFills[origin.display] == nil else { return }
        pendingResumes[origin.display]?.cancel()
        let id = UUID(), ticket = windows.mutationContext.capture()
        resumeIDs[origin.display] = id
        pendingResumes[origin.display] = Task { [weak self] in
            defer {
                if self?.resumeIDs[origin.display] == id {
                    self?.pendingResumes[origin.display] = nil
                    self?.resumeIDs[origin.display] = nil
                }
            }
            await WindowMutationScope.$ticket.withValue(ticket) {
                await self?.noteSurvivors(at: origin, topology: ticket.topology)
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                await self?.resume(origin, ticket: ticket)
            }
        }
    }

    private func resume(_ origin: SplitWorkspaceStore.Key, ticket: WindowMutationContext.Ticket) async {
        guard !Task.isCancelled, model.settings.learnSplits, currentWorkspaceKeys().contains(origin),
              windows.mutationContext.isCurrent(ticket, on: [origin.display], refreshSpaces: true),
              let record = workspaceStore[origin],
              let display = displays.displays.first(where: { $0.id.storageKey == origin.display }) else { return }
        guard ticket.topology.contains(display) else { return }
        let group = record.recovery?.frames(in: ticket.topology) ?? record.frames(in: ticket.topology)
        let found = await windows.visibleWindows(on: display.frame, primaryHeight: ticket.topology.primaryHeight,
                                                excluding: model.settings.tilingExcludedBundleIDs, retaining: group.map(\.window))
        guard !Task.isCancelled, currentWorkspaceKeys().contains(origin),
              windows.mutationContext.isCurrent(ticket, on: [origin.display], refreshSpaces: true),
              workspaceStore[origin]?.revision == record.revision else { return }
        for entry in record.restores where entry.restored && found.contains(where: { $0.window == entry.window }) {
            if entry.rejoin {
                joinSoon(pid: entry.window.pid, launched: false, createdWindowID: entry.window.windowID,
                         restoring: (others: entry.others, displayKey: origin.display))
            } else {
                workspaceStore.consumeReserved([entry.window], at: origin)
                workspaceStore.consumeRestores([entry.window], at: origin)
                armSoon()
            }
            return
        }
        var removed: [Bool] = []
        var unresolved = false
        for entry in group where !found.contains(where: { $0.window == entry.window }) {
            if record.closedReservations.contains(entry.window) { removed.append(false) }
            else if let kind = await windows.removalKind(of: entry.window) { removed.append(kind) }
            else { unresolved = true }
        }
        guard !Task.isCancelled, currentWorkspaceKeys().contains(origin),
              windows.mutationContext.isCurrent(ticket, on: [origin.display], refreshSpaces: true),
              workspaceStore[origin]?.revision == record.revision else { return }
        if !removed.isEmpty || record.recoveryPending || unresolved {
            fillSoon(group, displayKey: origin.display, minimised: removed.isEmpty ? record.pendingMinimised : removed.allSatisfy { $0 },
                     baselineAt: record.recovery?.baselineAt ?? record.baselineAt, origin: origin, topology: ticket.topology,
                     expectedRevision: record.revision)
        } else if group.allSatisfy({ entry in found.contains { $0.window == entry.window } }) {
            workspaceStore[origin]?.recoveryPending = false
            // The next general scan runs after a debounce. Once a suspended group
            // is confirmed unchanged, subscribe now so a close in that gap counts.
            if ownMoves == 0, !record.focusPaused, record.reserved.isEmpty, group.count > 1,
               watchers[origin.display]?.watched.isEmpty != false, found.count == group.count,
               group.allSatisfy({ member in
                   found.contains { $0.window == member.window && WindowService.matches($0.frame, member.frame) }
               }) {
                watch(found, display: display)
            }
        }
        armSoon()
    }
}
