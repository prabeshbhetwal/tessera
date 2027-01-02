import AppKit
import TesseraCore

extension SplitWatchers {
    /// Uses the existing identity poll's front-to-back snapshot. A sample is usable only while every watched
    /// member is present, so reading again after a departure cannot replace the evidence of what it covered.
    func rememberBackgroundWindows(_ rows: [[String: Any]]) {
        let stack = rows.compactMap { row -> (id: CGWindowID, pid: pid_t, bounds: CGRect)? in
            guard row[kCGWindowLayer as String] as? Int == 0, let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                  let dictionary = row[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary),
                  WindowInspection.mayBeVisible(row, bounds: bounds) else { return nil }
            return (id, pid, bounds)
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for (display, origin) in activeWorkspaceKeys {
            guard let watcher = watchers[display], !watcher.isBusy, !watcher.watched.isEmpty,
                  let record = workspaceStore[origin], !record.recoveryPending,
                  let bounds = record.topology.displays.first(where: { $0.key == display })?.bounds else { continue }
            let members = Set(watcher.watched.compactMap(\.windowID))
            let here = stack.filter { bounds.contains(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY)) }
            guard members.count == watcher.watched.count, members.isSubset(of: Set(here.map(\.id))) else { continue }
            let halfGap = (watchedDisplays[display]?.profile.gap ?? 0) / 2
            var ahead: [(id: CGWindowID, bounds: CGRect)] = []
            var background: [CGWindowID: SplitWorkspaceStore.BackgroundWindow] = [:]
            for entry in here {
                if members.contains(entry.id) {
                    ahead.append((entry.id, entry.bounds))
                    continue
                }
                guard entry.pid != ownPID else { continue }
                let covers = ahead.filter { overlapsWindow($0.bounds, entry.bounds) }
                guard !covers.isEmpty else { continue }
                let visible = WindowVisibility.exposedIndices(covers.map(\.bounds) + [entry.bounds]).contains(covers.count)
                if visible {
                    // An older window peeking through a configured seam is still behind the tiles.
                    let expanded = covers.map { $0.bounds.insetBy(dx: -halfGap, dy: -halfGap) }
                    guard halfGap > 0, !WindowVisibility.exposedIndices(expanded + [entry.bounds]).contains(covers.count) else { continue }
                }
                background[entry.id] = .init(pid: entry.pid,
                    frame: CoordinateSpace.fromAX(entry.bounds, primaryHeight: record.topology.primaryHeight),
                    coveringMembers: Set(covers.map(\.id)), visibleThroughGap: visible)
            }
            if background != record.backgroundWindows {
                workspaceStore[origin]?.backgroundWindows = background
            }
        }
    }

    /// A closed tile can expose an old background window. Recover the existing group while leaving that outsider
    /// in place, only when the old stack and the current order both support it.
    func blockingWindows(in visible: ManagedWindowGroup, group: ManagedWindowGroup,
                         departed: ManagedWindowGroup, background: [CGWindowID: SplitWorkspaceStore.BackgroundWindow],
                         affected: [CGRect]? = nil, reportingOn display: CGDirectDisplayID? = nil)
        -> ManagedWindowGroup {
        let members = group.map(\.window)
        return visible.indices.compactMap { index in
            let outsider = visible[index]
            if members.contains(outsider.window) { return nil }
            if let affected, !affected.contains(where: { overlapsWindow($0, outsider.frame) }) { return nil }
            func blocked(_ reason: String) -> (window: WindowRef, frame: CGRect) {
                if let display {
                    let id = outsider.window.windowID ?? 0
                    lifecycleLog.notice("Close blocked on display \(display) by pid \(outsider.window.pid) window \(id): \(reason, privacy: .public)")
                }
                return outsider
            }
            guard let id = outsider.window.windowID, let saved = background[id], saved.pid == outsider.window.pid
            else { return blocked("no matching background window") }
            guard WindowService.near(saved.frame, outsider.frame) else { return blocked("background window moved") }
            // Activating a tile activates its whole app. A sibling previously underneath
            // may still be behind that tile. Keep a raised or newly focused sibling safe.
            if probe.appInfo(outsider.window.pid)?.isFrontmost == true,
               !visible.prefix(index).contains(where: {
                   $0.window.pid == outsider.window.pid && members.contains($0.window)
               }) { return blocked("active window") }
            let exposedByDeparture = departed.contains { entry in
                entry.window.windowID.map(saved.coveringMembers.contains) == true && overlapsWindow(entry.frame, outsider.frame)
            }
            guard exposedByDeparture || saved.visibleThroughGap else { return blocked("not exposed by this close") }
            let raised = visible.dropFirst(index + 1).contains {
                members.contains($0.window) && overlapsWindow($0.frame, outsider.frame)
            }
            return raised ? blocked("raised over another tile") : nil
        }
    }

    func workspaceKey(_ display: String, ticket: WindowMutationContext.Ticket? = nil) -> SplitWorkspaceStore.Key {
        let snapshot = ticket ?? windows.mutationContext.capture()
        return .init(display: display, space: snapshot.workspaces[display])
    }

    func currentWorkspaceKeys() -> Set<SplitWorkspaceStore.Key> {
        let ticket = windows.mutationContext.capture()
        return Set(displays.displays.map { workspaceKey($0.id.storageKey, ticket: ticket) })
    }
    func scopedWorkspaceKeys() -> Set<SplitWorkspaceStore.Key> {
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        return Set(ticket.topology.keys.map { workspaceKey($0, ticket: ticket) })
    }

    func rememberWorkspace(_ group: ManagedWindowGroup, display: DisplayContext) -> Bool {
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture(), displayKey = display.id.storageKey
        guard ticket.topology.contains(display), windows.mutationContext.isCurrent(ticket, on: [displayKey], refreshSpaces: true) else { return false }
        let next = workspaceKey(displayKey, ticket: ticket)
        if let old = activeWorkspaceKeys[displayKey], old != next,
           let snapshot = watchers[displayKey]?.settledGroup, !snapshot.group.isEmpty,
           let record = workspaceStore[old] {
            workspaceStore.remember(snapshot.group, at: old, topology: record.topology, baselineAt: snapshot.at,
                                    retainingReservations: true)
        }
        activeWorkspaceKeys[displayKey] = next
        watchedDisplays[displayKey] = display
        workspaceStore.remember(group, at: next, topology: ticket.topology, baselineAt: .now)
        if let record = workspaceStore[next] {
            let excluded = record.reserved.map(\.window).filter { model.settings.tilingExcludedBundleIDs.contains($0.bundleID ?? "") }
            if !excluded.isEmpty { workspaceStore.consumeReserved(excluded, at: next) }
        }
        workspaceStore.prune(active: currentWorkspaceKeys())
        return true
    }

    func snapshotActiveWorkspaces() {
        for (display, key) in activeWorkspaceKeys {
            guard let old = workspaceStore[key] else { continue }
            if let group = fillGroups[display], !group.isEmpty {
                workspaceStore.remember(group, at: key, topology: old.topology, baselineAt: old.baselineAt,
                                        retainingReservations: true)
                workspaceStore[key]?.recoveryPending = true
            } else { snapshotSettledGroup(on: display) }
        }
    }

    func snapshotSettledGroup(on display: String) {
        guard let key = activeWorkspaceKeys[display], let old = workspaceStore[key],
              let snapshot = watchers[display]?.settledGroup, !snapshot.group.isEmpty else { return }
        workspaceStore.remember(snapshot.group, at: key, topology: old.topology, baselineAt: snapshot.at,
                                retainingReservations: true)
    }

    func contextsChanged(spaceNotification: Bool, retry: Bool = false) {
        if !retry {
            windows.mutationContext.invalidateTopology(spaceNotification: spaceNotification)
            pendingContextSpaceChange = pendingContextSpaceChange || spaceNotification
        }
        let change = windows.mutationContext.consumeChanges(spaceNotification: false)
        guard change.ready else {
            guard pendingContextRefresh == nil else { return }
            pendingContextRefresh = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                pendingContextRefresh = nil
                contextsChanged(spaceNotification: pendingContextSpaceChange, retry: true)
            }
            return
        }
        pendingContextRefresh?.cancel()
        pendingContextRefresh = nil
        let spaceNotification = pendingContextSpaceChange
        pendingContextSpaceChange = false
        if spaceNotification { onSpaceChange?() }
        if model.settings.learnSplits {
            presenceTracker.invalidateForContextChange(spaceChanged: spaceNotification)
            snapshotActiveWorkspaces()
        }
        let ticket = windows.mutationContext.snapshot()
        displays.refresh(using: ticket.topology)
        guard model.settings.learnSplits else { return }
        // Two identical monitors without a UUID share a key: keep the first rather than trap.
        let current = Dictionary(displays.displays.map { ($0.id.storageKey, $0) }, uniquingKeysWith: { first, _ in first })
        var affected = Set(watchedDisplays.keys.filter { watchedDisplays[$0] != current[$0] })
        affected.formUnion(current.filter { !ticket.topology.contains($0.value) }.keys)
        if !change.topology { windows.mutationContext.invalidateLayouts(on: affected) }
        for (key, previous) in activeWorkspaceKeys where previous != workspaceKey(key, ticket: ticket) { affected.insert(key) }
        // WindowServer can report a reconnected display before AppKit does. The first
        // pass retired its watcher, so the converged pass has no active key to compare.
        for key in current.keys where activeWorkspaceKeys[key] == nil
            && workspaceStore[workspaceKey(key, ticket: ticket)] != nil { affected.insert(key) }
        if !change.topology { affected.formUnion(change.displays) }

        if change.topology {
            startupRestore?.cancel()
            // Looks stay: one begun before the change stops itself on the topology check; one begun after it is valid.
            cancelPendingWork(includingLooks: false)
        } else {
            for key in affected {
                pendingFills[key]?.cancel(); pendingFills[key] = nil
                fillIDs[key] = nil; fillGroups[key] = nil
                pendingResumes[key]?.cancel(); pendingResumes[key] = nil; resumeIDs[key] = nil
            }
        }
        if change.topology { stopSoloObservers() }
        for key in affected {
            watchers[key]?.stop()
            stopSolo(on: key)
        }
        for key in Array(watchers.keys) where current[key] == nil { retireWatcher(key) }
        if spaceNotification || change.topology { workspaceStore.discardUnknown(on: affected.union(change.displays)) }
        for (key, display) in current {
            activeWorkspaceKeys[key] = workspaceKey(key, ticket: ticket)
            if watchedDisplays[key] != nil { watchedDisplays[key] = display }
            if change.topology, !affected.contains(key), ticket.topology.contains(display) { watchers[key]?.renewContext(ticket) }
        }
        noLearn = noLearn.filter { current[$0.display] != nil }
        let resume = change.topology ? Set(current.keys) : affected
        for key in resume {
            guard let origin = activeWorkspaceKeys[key], origin.space != nil else { continue }
            resumeWorkspace(origin)
        }
        workspaceStore.prune(active: currentWorkspaceKeys())
        reconcileTopologyWhenReady()
        armSoon(after: .seconds(1))
    }

    func trackMinimised(_ window: WindowRef, others: [WindowRef], displayKey: String, rejoin: Bool = true) {
        let key = activeWorkspaceKeys[displayKey] ?? workspaceKey(displayKey)
        workspaceStore.trackRestore(window, others: others, at: key, rejoin: rejoin)
        minimisedWindows.add(window, others: others, displayKey: displayKey)
    }

    func restoredWindow(_ window: WindowRef) {
        guard let (origin, entry) = workspaceStore.restored(window), currentWorkspaceKeys().contains(origin) else { return }
        if entry.rejoin {
            joinSoon(pid: window.pid, launched: false, createdWindowID: window.windowID,
                     restoring: (others: entry.others, displayKey: origin.display))
        } else {
            workspaceStore.consumeReserved([window], at: origin)
            workspaceStore.consumeRestores([window], at: origin)
            if workspaceStore[origin]?.recoveryPending == true { resumeWorkspace(origin) }
            else { armSoon() }
        }
    }

    func closedMinimisedWindow(_ window: WindowRef) {
        let keepReopen = model.settings.learnSplits && model.settings.splitFillsClosedGap
        let affected = workspaceStore.destroyedWhileMinimised(window, retainReopen: keepReopen)
        for origin in affected.intersection(currentWorkspaceKeys()) {
            cancelLayouts([origin.display])
            resumeWorkspace(origin)
        }
    }

    func reserveMembers(_ refs: [WindowRef], on displayKey: String, minimised: Bool) async {
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        let key = activeWorkspaceKeys[displayKey] ?? workspaceKey(displayKey, ticket: ticket)
        guard let record = workspaceStore[key] else { return }
        let refs = refs.filter { ref in
            guard minimised else { return true }
            // A destroyed window can still read as minimised. Its slot is on its way to being filled, not kept.
            guard !record.closedReservations.contains(ref) else { return false }
            return !record.restores.contains { $0.window == ref } || !record.reserved.contains { $0.window == ref }
        }
        guard !refs.isEmpty else { return }
        var entries = record.frames(in: ticket.topology).filter { refs.contains($0.window) }
        for index in entries.indices {
            if let frame = await windows.placement(of: entries[index].window, after: record.baselineAt,
                                                   primaryHeight: ticket.topology.primaryHeight) { entries[index].frame = frame }
        }
        guard !Task.isCancelled, windows.mutationContext.isCurrent(ticket, on: [displayKey], refreshSpaces: true),
              workspaceStore[key]?.revision == record.revision else { return }
        workspaceStore.reserve(entries, at: key)
        if minimised {
            let others = record.members.map(\.window).filter { !refs.contains($0) }
            for ref in refs { trackMinimised(ref, others: others, displayKey: displayKey, rejoin: false) }
        }
    }

    func recoveredWorkspace(_ group: ManagedWindowGroup, displayKey: String, baselineAt: ContinuousClock.Instant = .now) {
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture(), key = workspaceKey(displayKey, ticket: ticket)
        guard windows.mutationContext.isCurrent(ticket, on: [displayKey], refreshSpaces: true) else { return }
        workspaceStore.remember(group, at: key, topology: ticket.topology, baselineAt: baselineAt)
        workspaceStore[key]?.recoveryPending = false
    }

    func publishJoinedGroup(_ group: ManagedWindowGroup, joined: [WindowRef], replacing reservations: [SplitWorkspaceStore.ReopenedReservation],
                            display: DisplayContext, ticket: WindowMutationContext.Ticket, revision: UInt64?,
                            claim: () -> Bool = { true }) -> Bool {
        let displayKey = display.id.storageKey
        let key = workspaceKey(displayKey, ticket: ticket)
        guard !Task.isCancelled, displays.displays.contains(display), workspaceStore[key]?.revision == revision,
              ticket.topology.contains(display), windows.mutationContext.isCurrent(ticket, on: [displayKey], refreshSpaces: true),
              claim(),
              WindowMutationScope.$ticket.withValue(ticket, operation: { watch(group, display: display) }),
              workspaceStore.consumeJoin(joined, replacing: reservations, at: key) else { return false }
        workspaceStore[key]?.recoveryPending = false
        return true
    }

    func unhiddenApp(_ pid: pid_t) {
        unhidden[pid] = Date()
        presenceTracker.markUnhidden(pid)
        let active = currentWorkspaceKeys()
        for (key, record) in Array(workspaceStore.records) {
            if !record.recoveryPending {
                let hiddenReserved = record.reserved.map(\.window).filter { window in
                    window.pid == pid && !record.closedReservations.contains(window)
                        && !record.restores.contains { $0.window == window }
                }
                if !hiddenReserved.isEmpty { workspaceStore.consumeReserved(hiddenReserved, at: key) }
            } else if active.contains(key), record.members.contains(where: { $0.window.pid == pid }) {
                workspaceStore[key]?.retryAfter = nil
                resumeWorkspace(key)
            }
        }
        armSoon()
    }
}

func overlapsWindow(_ a: CGRect, _ b: CGRect) -> Bool {
    let intersection = a.intersection(b)
    return intersection.width > 1 && intersection.height > 1
}
