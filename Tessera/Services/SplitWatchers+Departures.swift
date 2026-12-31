import AppKit
import TesseraCore

extension SplitWatchers {
    /// An app can recreate its Accessibility tree without replacing the window.
    /// Accept a new element only for a unique, unchanged surface during this recovery.
    /// Event callbacks and the rest of the app continue to require exact element identity.
    func recoveryReferences(_ group: ManagedWindowGroup, visible: ManagedWindowGroup,
                            origin: SplitWorkspaceStore.Key, topology: WindowTopology) -> ManagedWindowGroup? {
        let record = workspaceStore[origin]
        var replacements: [(old: WindowRef, new: WindowRef)] = []
        for entry in group {
            let old = entry.window
            guard let id = old.windowID else { continue }
            let matches = visible.filter { $0.window.windowID == id }
            guard let match = matches.first else { continue }
            guard matches.count == 1 else { return nil }
            if match.window == old { continue }
            guard group.count(where: { $0.window.windowID == id }) == 1,
                  old.pid == match.window.pid, let bundle = old.bundleID, bundle == match.window.bundleID,
                  record?.reserved.contains(where: { $0.window == old }) != true,
                  record?.restores.contains(where: { $0.window == old }) != true,
                  pendingNewWindows[old.pid]?.contains(id) != true else { return nil }
            let baseline = record?.survivors.flatMap { seen in
                seen.topology == topology ? seen.group.first { $0.window == old }?.frame : nil
            } ?? entry.frame
            guard WindowService.matches(match.frame, baseline) else { return nil }
            replacements.append((old, match.window))
        }
        guard !replacements.isEmpty else { return group }
        func updated(_ entries: ManagedWindowGroup) -> ManagedWindowGroup {
            entries.map { entry in
                (replacements.first { $0.old == entry.window }?.new ?? entry.window, entry.frame)
            }
        }
        if let seen = record?.survivors { workspaceStore[origin]?.survivors = (updated(seen.group), seen.topology) }
        if let recovery = record?.recovery { workspaceStore[origin]?.recovery?.group = updated(recovery.group) }
        return updated(group)
    }

    struct Departures {
        var closed: ManagedWindowGroup = []
        var minimised: [WindowRef] = []
        var protected: ManagedWindowGroup = []
        var protectedMinis: [WindowRef] = []
        var closedRefs: [WindowRef] = []
        var strayed: [WindowRef] = []
    }

    /// AX can lag a close, or keep answering for a window ordered out. Only confirmed
    /// departures become vacancies. No workspace changes are published during these reads.
    func departures(_ absent: ManagedWindowGroup, previouslyAbsent: inout Set<CGWindowID>,
                    record: SplitWorkspaceStore.Record?, baselineAt: ContinuousClock.Instant, display: DisplayContext,
                    settings: TesseraSettings, ticket: WindowMutationContext.Ticket) async -> Departures? {
        let displayKey = display.id.storageKey
        let repeated = previouslyAbsent
        previouslyAbsent = Set(absent.compactMap(\.window.windowID))
        var leaving = Departures()
        for entry in absent {
            var removal: Bool?
            if record?.closedReservations.contains(entry.window) == true { removal = false }
            else { removal = await windows.removalKind(of: entry.window) }
            if removal == nil, let id = entry.window.windowID, repeated.contains(id), await windows.isPutAway(entry.window) {
                removal = false
            }
            guard !Task.isCancelled, windows.mutationContext.isCurrent(ticket, on: [displayKey], refreshSpaces: true),
                  layoutSettingsMatch(settings, on: displayKey), displays.displays.contains(display) else { return nil }
            guard let minimised = removal else {
                if windows.facts.isHidden(entry.window.pid) { leaving.protected.append(entry); continue }
                guard let frame = await windows.frame(of: entry.window),
                      !display.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return nil }
                leaving.strayed.append(entry.window)
                continue
            }
            if !minimised { leaving.closedRefs.append(entry.window) }
            let keep = minimised ? !settings.minimiseFillsGap
                : settings.splitOnCloseKeepsRunning == .leaveSpace && probe.isRunning(entry.window.pid)
            if keep {
                leaving.protected.append(entry)
                if minimised { leaving.protectedMinis.append(entry.window) }
            } else {
                leaving.closed.append(entry)
                if minimised { leaving.minimised.append(entry.window) }
            }
        }
        func latest(_ entries: ManagedWindowGroup) async -> ManagedWindowGroup {
            var entries = entries
            for i in entries.indices {
                if let frame = await windows.placement(of: entries[i].window, after: baselineAt,
                                                       primaryHeight: ticket.topology.primaryHeight) {
                    entries[i].frame = frame
                }
            }
            return entries
        }
        leaving.closed = await latest(leaving.closed)
        leaving.protected = await latest(leaving.protected)
        // A quit during the reads above can no longer leave a running-app reservation.
        // Start a fresh look so all of this app's windows are classified together.
        for entry in leaving.protected where leaving.closedRefs.contains(entry.window) {
            guard probe.isRunning(entry.window.pid) else { return nil }
        }
        return leaving
    }
}
