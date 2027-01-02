import AppKit
import TesseraCore

/// Named layouts and Restore My Desk: read every window once and plan which goes where (`ArrangePlan`).
/// `CommandExecutor+Arrange.swift` moves them.
extension CommandExecutor {
    func applyLayout(_ name: String, source: CommandSource) async throws(Failure) -> CommandResult {
        guard let layout = model.settings.namedLayout(name) else { throw Failure(message: "No layout named “\(name)”") }
        return try await arrange(.layout(layout.name), source: source) { desk in
            Arrangement(plan: ArrangePlan.layout(layout.places, windows: desk.open, displays: displays.displays,
                                                 running: Self.runningApps(), excluding: Set(model.settings.excludedBundleIDs)))
        }
    }

    /// Saves where windows are now. `replacing` updates a layout that is there; otherwise the name must be free.
    func saveLayout(_ name: String, replacing: Bool) async throws(Failure) -> CommandResult {
        let name = NamedLayout.cleaned(name)
        try checkLayoutName(name, replacing: replacing)
        let desk = try await readDesk()
        let connected = displays.displays
        let places = desk.open.compactMap { window in
            DisplayResolver.display(containing: window.frame, in: connected)
                .flatMap { WindowPlace(bundleID: window.bundleID, frame: window.frame, on: $0) }
        }
        guard !places.isEmpty else { throw Failure(message: "No windows to save in a layout") }
        try requireSettingsEditable()
        // The list may have changed while the windows were read.
        try checkLayoutName(name, replacing: replacing)
        try beginChanges()
        model.settings.saveLayout(name, places: places)
        guard let saved = model.settings.namedLayout(name) else { throw Failure(message: "Couldn’t save the layout") }
        if let display = connected.inUse {
            onEvent?(.windowless(.layoutSaved(name: saved.name, windows: saved.places.count, updated: replacing),
                                 source: .menu, display: display))
        }
        let left = desk.skipped + desk.open.count - saved.places.count
        return CommandResult(ok: true, message: "\(replacing ? "Updated" : "Saved") \(saved.name) · \(saved.windowCount)"
            + (left > 0 ? " (\(left) skipped)" : ""))
    }

    private func checkLayoutName(_ name: String, replacing: Bool) throws(Failure) {
        if replacing {
            guard model.settings.namedLayout(name) != nil else { throw Failure(message: "No layout named “\(name)”") }
        } else if let problem = model.settings.layoutNameProblem(name) { throw Failure(message: problem) }
    }

    /// The newest remembered desk that would move something. Pressed again with nothing else moved since, the one before.
    func restoreDesk(source: CommandSource) async throws(Failure) -> CommandResult {
        try await arrange(.desk, source: source) { [model] desk async throws(Failure) in
            let excluded = Set(model.settings.excludedBundleIDs), connected = displays.displays
            let history = model.deskMemory.history(for: DeskMemory.key(for: connected)).compactMap { desk -> SavedDesk? in
                var desk = desk
                desk.windows.removeAll { excluded.contains($0.place.bundleID) }
                return desk.windows.isEmpty ? nil : desk
            }
            let server = await windows.readWindowServer(), saved = history.flatMap(\.windows)
            let starts = windows.facts.starts(saved.compactMap(\.pid) + desk.open.compactMap { $0.identity?.pid })
            let away = server.existing.subtracting(desk.open.compactMap(\.identity)), running = Self.runningApps()
            let several = await appsWithMoreWindows(Set(saved.map(\.place.bundleID)), desk: desk, server: server)
            let last = model.restoredDesk(windows.moves, seeing: desk.open)
            let choice = DeskChoice(history, after: last?.id, again: last?.triesAgain == true) { remembered in
                ArrangePlan.desk(remembered.windows, windows: desk.open, displays: connected, running: running,
                                 starts: starts, away: away, several: several)
            }
            switch choice {
            case .restore(let desk, let plan)?:
                return Arrangement(plan: plan, from: DeskTime.text(desk.updated), restored: desk.id)
            case .inPlace(_, let plan)?: return Arrangement(plan: plan)
            case .oldest(let desk, let isInPlace)?:
                return Arrangement(plan: ArrangePlan(), from: DeskTime.text(desk.updated), oldest: isInPlace ? .inPlace : .notReached)
            case nil:
                throw Failure(message: model.settings.remembersDesk
                    ? "Nothing to restore yet for these displays"
                    : "Restore My Desk isn’t remembering windows. Turn it on in Settings › Splits.")
            }
        }
    }

    /// Apps whose only window here can't be taken for the remembered one, because another is on another desktop, hidden,
    /// minimised or didn't answer.
    private func appsWithMoreWindows(_ apps: Set<String>, desk: DeskRead, server: WindowServerRead) async -> Set<String> {
        let known = Set(desk.open.compactMap(\.identity)), facts = windows.facts
        var several: Set<String> = []
        for bundleID in apps {
            let here = desk.windows.filter { $0.window.bundleID == bundleID }
            guard here.count == 1, let pid = here.first?.window.pid else { continue }
            let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier) + [pid])
            let onScreen = server.existing.filter { pids.contains($0.pid) && server.onScreen[$0.windowID] != nil }.count
            if desk.skipped > 0, onScreen > 1 { several.insert(bundleID); continue }
            let elsewhere = server.outOfSight.contains {
                pids.contains($0.pid) && !known.contains($0) && facts.isOnADesktop($0.windowID) != false
            }
            if elsewhere { several.insert(bundleID); continue }
            for pid in pids where await windows.hasMinimisedWindow(pid: pid) { several.insert(bundleID) }
        }
        return several
    }

    /// Every window on every display, or a failure when that can't be trusted: a display or Space changed meanwhile.
    func readDesk() async throws(Failure) -> DeskRead {
        guard Permissions.isAccessibilityTrusted else {
            throw Failure(message: "Tessera needs Accessibility permission to move windows")
        }
        // Read a glide or a join half way and its windows would look moved by hand.
        let deadline = ContinuousClock.now + .seconds(1.5)
        while splitWatcher.ownMoves > 0, .now < deadline {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { throw Failure(message: "Interrupted; try again") }
        }
        let context = windows.mutationContext, ticket = WindowMutationScope.ticket ?? context.capture()
        let connected = displays.displays
        guard let display = connected.inUse else { throw Failure(message: "No such display") }
        let desk = await windows.readDesk(on: connected, primaryHeight: ticket.topology.primaryHeight,
                                          excluding: Set(model.settings.excludedBundleIDs))
        guard context.isCurrent(ticket, on: Set(connected.map(\.id.storageKey)), refreshSpaces: true),
              displays.displays == connected else { throw failure(ticket, on: display, reason: WindowService.changedMessage) }
        return desk
    }

    private static func runningApps() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }
}
