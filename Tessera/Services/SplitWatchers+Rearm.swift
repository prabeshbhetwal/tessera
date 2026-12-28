import AppKit
import TesseraCore

extension SplitWatchers {
    func readAndArm(_ display: DisplayContext) async {
        guard pendingResumes[display.id.storageKey] == nil else { return }
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        guard ticket.topology.contains(display) else { return }
        let origin = workspaceKey(display.id.storageKey, ticket: ticket)
        let current = watchers[display.id.storageKey]
        if current?.isReservingMinimised == true { return }
        let revision = current?.revision
        // A pending recovery's own windows count even when covered: only their absence gives the display away.
        let recovering = pendingFills[origin.display] == nil && workspaceStore[origin]?.recoveryPending == true
        let read = await windows.visibleWindowsCounted(on: display.frame, primaryHeight: ticket.topology.primaryHeight,
                                                      excluding: model.settings.tilingExcludedBundleIDs,
                                                      retaining: recovering ? (workspaceStore[origin]?.members.map(\.window) ?? []) : [])
        let found = read.found
        guard !Task.isCancelled, watchers[display.id.storageKey] === current,
              current?.revision == revision, displays.displays.contains(display),
              windows.mutationContext.isCurrent(ticket, on: [display.id.storageKey], refreshSpaces: true) else { return }
        if pendingFills[origin.display] == nil, let record = workspaceStore[origin], record.recoveryPending {
            // A recovery waits for its own windows. Once two or more other windows hold the display and none of the
            // record's is among them, the space it kept is gone: let them be watched, or nothing joins here again.
            let related = found.contains { entry in record.members.contains { $0.window == entry.window } }
            // An app that did not answer may hold the recovery's own windows: no evidence the space is gone.
            let displaced = !related && found.count > 1 && read.skipped == 0
            // Out of retries, the windows left are watched where they stand. A group with every window away (hidden)
            // has none to watch: it tries again only once one is back.
            let spent = record.recoveryRetries >= Self.recoveryRetryLimit
            guard displaced || (spent && !record.group.isEmpty) else {
                if !spent || related, record.retryAfter.map({ $0 <= .now }) ?? true {
                    workspaceStore[origin]?.recoveryRetries += 1
                    resumeWorkspace(origin)
                }
                return
            }
            lifecycleLog.notice("Recovery abandoned: \(displaced ? "other windows hold the display" : "out of retries", privacy: .public)")
            recoveredWorkspace(found.filter { entry in record.members.contains { $0.window == entry.window } }, displayKey: origin.display)
        }
        await arm(found, on: display, completeRead: read.skipped == 0)
    }

    /// Reconciles one display snapshot before replacing its managed window group.
    func arm(_ found: [(window: WindowRef, frame: CGRect)], on display: DisplayContext, completeRead: Bool = true) async {
        // A Tessera move began while reading: its end arms again from settled frames.
        guard !Task.isCancelled, ownMoves == 0 else { return }
        guard pendingFills[display.id.storageKey] == nil, pendingResumes[display.id.storageKey] == nil else { return }
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        guard ticket.topology.contains(display), windows.mutationContext.isCurrent(ticket, on: [display.id.storageKey], refreshSpaces: true) else { return }
        let current = watchers[display.id.storageKey]
        if current?.isReservingMinimised == true { return }
        let revision = current?.revision
        if !completeRead || found.count != 1 { stopSolo(on: display.id.storageKey) }
        let origin = workspaceKey(display.id.storageKey, ticket: ticket)
        // A focus move (`Maximize` / `Center`) covers its peers without closing them; keep the cohort intact until
        // the user snaps back, undoes or arranges a non-overlapping layout.
        if workspaceStore[origin]?.focusPaused == true {
            let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
            if found.count > 1,
               case .success = SplitLearner.learn(found.map { ($0.window.bundleID, $0.frame) }, usable: usable, gap: display.profile.gap) {
                workspaceStore.setFocusPaused(false, at: origin)
            } else {
                return
            }
        }
        if let current {
            let missing = current.watched.filter { window in !found.contains { $0.window == window } }
            if missing.isEmpty { missingAttempts[display.id.storageKey] = nil }
            var removed: [Bool] = []
            var protectedMinimised: [WindowRef] = []
            for window in missing {
                if model.settings.tilingExcludedBundleIDs.contains(window.bundleID ?? "") { continue }
                if let kind = await windows.removalKind(of: window) {
                    if kind, !model.settings.minimiseFillsGap { protectedMinimised.append(window) }
                    else { removed.append(kind) }
                }
            }
            guard !Task.isCancelled, ownMoves == 0, current.revision == revision,
                  windows.mutationContext.isCurrent(ticket, on: [display.id.storageKey], refreshSpaces: true) else { return }
            if !protectedMinimised.isEmpty {
                await reserveMembers(protectedMinimised, on: display.id.storageKey, minimised: true)
            }
            let hiddenMembers = missing.filter { NSRunningApplication(processIdentifier: $0.pid)?.isHidden == true }
            if !hiddenMembers.isEmpty { await reserveMembers(hiddenMembers, on: display.id.storageKey, minimised: false) }
            guard !Task.isCancelled, current.revision == revision else { return }
            if !removed.isEmpty {
                lifecycleLog.notice("Reconciled window removal during re-arm")
                current.closed(minimised: removed.allSatisfy { $0 })
                return
            }
            let hidden = missing.allSatisfy { NSRunningApplication(processIdentifier: $0.pid)?.isHidden == true }
            if !missing.isEmpty, !hidden {
                var unresolved = false
                for window in missing where NSRunningApplication(processIdentifier: window.pid)?.isHidden != true {
                    if model.settings.tilingExcludedBundleIDs.contains(window.bundleID ?? "") { continue }
                    if protectedMinimised.contains(window) { continue }
                    // A verified move onto another display detaches a member. An unavailable AX response does not.
                    if let frame = await windows.frame(of: window),
                       !display.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) { continue }
                    unresolved = true
                }
                guard !Task.isCancelled, ownMoves == 0, current.revision == revision,
                  windows.mutationContext.isCurrent(ticket, on: [display.id.storageKey], refreshSpaces: true) else { return }
                if unresolved {
                    if missingAttempts[display.id.storageKey, default: 0] < 3 {
                        missingAttempts[display.id.storageKey, default: 0] += 1
                        armSoon(after: .milliseconds(200))
                    }
                    // Fast retries may end; ownership must survive until a removal or departure is confirmed.
                    // The identity timer and Workspace termination handler continue from this same group.
                    return
                }
            }
        }
        // Same windows, or a hand adjustment mid-way (a drag can overlap windows for a moment): leave it be.
        if current?.isBusy == true { return }
        if let current, let scoped = Self.managedJoinWindows(in: found, cohort: current.watched),
           current.watches(scoped) {
            current.renewIfStale(ticket)
            return
        }
        let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
        let frames = found.map { (bundleID: $0.window.bundleID, frame: $0.frame) }
        guard found.count > 1, case .success = SplitLearner.learn(frames, usable: usable, gap: display.profile.gap)
        else {
            if let group = groupInFront(of: found, at: origin),
               case .success = SplitLearner.learn(group.map { ($0.window.bundleID, $0.frame) }, usable: usable, gap: display.profile.gap) {
                watch(group, display: display)
                return
            }
            current?.stop()
            if completeRead { observeSolo(found, on: display, ticket: ticket) }
            return
        }
        missingAttempts[display.id.storageKey] = nil
        watch(found, display: display)
    }
}
