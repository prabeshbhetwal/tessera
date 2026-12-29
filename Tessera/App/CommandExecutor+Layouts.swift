import AppKit
import TesseraCore

/// Named layouts and Restore My Desk: read every window once, plan which goes where (`ArrangePlan`), then move them in
/// one group with one undo step.
extension CommandExecutor {
    func applyLayout(_ name: String, source: CommandSource) async throws(Failure) -> CommandResult {
        guard let layout = model.settings.namedLayout(name) else { throw Failure(message: "No layout named “\(name)”") }
        let excluded = Set(model.settings.excludedBundleIDs)
        let places = layout.places.filter { !excluded.contains($0.bundleID) }
        return try await arrange(.layout(layout.name), source: source) { desk in
            ArrangePlan.layout(places, windows: desk.open, displays: displays.displays, running: Self.runningApps())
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

    func restoreDesk(source: CommandSource) async throws(Failure) -> CommandResult {
        try await arrange(.desk, source: source) { [model] desk async throws(Failure) in
            let excluded = Set(model.settings.excludedBundleIDs)
            let saved = model.deskMemory.desk(for: DeskMemory.key(for: displays.displays))?.windows
                .filter { !excluded.contains($0.place.bundleID) } ?? []
            guard !saved.isEmpty else {
                throw Failure(message: model.settings.remembersDesk
                    ? "Nothing to restore yet for these displays"
                    : "Restore My Desk isn’t remembering windows. Turn it on in Settings › Splits.")
            }
            let server = await windows.readWindowServer()
            return ArrangePlan.desk(saved, windows: desk.open, displays: displays.displays, running: Self.runningApps(),
                                    away: server.existing.subtracting(desk.open.compactMap(\.identity)),
                                    several: await appsWithMoreWindows(saved, desk: desk, server: server))
        }
    }

    /// Apps whose only window here can't be taken for the remembered one, because another is minimised or didn't answer.
    /// Asked only about apps that have no window number to go by.
    private func appsWithMoreWindows(_ saved: [SavedDesk.Window], desk: DeskRead, server: WindowServerRead) async -> Set<String> {
        let known = Set(desk.open.compactMap(\.identity))
        var several: Set<String> = []
        for entry in saved where entry.identity.map(known.contains) != true {
            let bundleID = entry.place.bundleID
            let here = desk.windows.filter { $0.window.bundleID == bundleID }
            guard here.count == 1, let pid = here.first?.window.pid, !several.contains(bundleID) else { continue }
            let onScreen = server.existing.filter { $0.pid == pid && server.onScreen[$0.windowID] != nil }.count
            if desk.skipped > 0, onScreen > 1 { several.insert(bundleID) }
            else if await windows.hasMinimisedWindow(pid: pid) { several.insert(bundleID) }
        }
        return several
    }

    /// Every window on every display, or a failure when that can't be trusted: a display or Space changed meanwhile.
    private func readDesk() async throws(Failure) -> DeskRead {
        guard Permissions.isAccessibilityTrusted else {
            throw Failure(message: "Tessera needs Accessibility permission to move windows")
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

    private func arrange(_ subject: ArrangeReport.Subject, source: CommandSource,
                         plan makePlan: (DeskRead) async throws(Failure) -> ArrangePlan) async throws(Failure) -> CommandResult {
        try await arranging(.arrange(subject), on: displays.displays.inUse, source: source) { () async throws(Failure) in
            let desk: DeskRead, plan: ArrangePlan
            do throws(Failure) {
                desk = try await readDesk()
                plan = try await makePlan(desk)
            } catch {
                // Undo has already spoken for this command, whatever else went wrong while it was reading.
                throw tileScan?.calledOff == true ? Self.tileUndone : error
            }
            guard tileScan?.calledOff != true else { throw Self.tileUndone }
            tileScan = nil
            var report = ArrangeReport(subject: subject, moved: 0, settled: plan.settled.count, skips: plan.skips, away: plan.away)
            guard !plan.moves.isEmpty else {
                try beginChanges()
                return finish(report, marker: nil, note: "", source: source)
            }
            let original = WindowMutationScope.ticket ?? windows.mutationContext.capture()
            // Where the windows go, and where they leave.
            let touched = Set(plan.moves.map(\.display)).union(plan.moves.compactMap { move in
                DisplayResolver.display(containing: desk.open[move.window].frame, in: displays.displays)?.id.storageKey
            })
            try beginChanges()
            let before = touched.sorted().map { splitWatcher.snapshotWorkspace($0, ticket: original) }
            guard let display = displays.displays.first(where: { touched.contains($0.id.storageKey) }) else {
                throw Failure(message: WindowService.changedMessage)
            }
            guard let ticket = windows.mutationContext.overridingLayouts(original, on: touched) else {
                throw failure(original, on: display, reason: WindowService.changedMessage)
            }
            splitWatcher.explicitLayout(on: touched, ticket: ticket)
            let result: (moved: Int, refused: [WindowRef], constrained: Int, marker: Int?)
            do {
                result = try await WindowMutationScope.$ticket.withValue(ticket) {
                    try await move(plan.moves, of: desk, before: before, display: display, ticket: ticket)
                }
            } catch let error as Failure { throw error } catch { throw Failure(message: "Interrupted; try again") }
            report.moved = result.moved
            report.skips += result.refused.map { .refused($0.bundleID ?? "") }
            let note = result.constrained == 0 ? ""
                : " · \(result.constrained) kept \(result.constrained == 1 ? "its" : "their") own size"
            return finish(report, marker: result.marker, note: note, source: source)
        }
    }

    /// Moves the windows as one group. A window that refuses its place stays put and the others still go: unlike a Tile,
    /// no window here depends on its neighbours.
    private func move(_ moves: [ArrangePlan.Move], of desk: DeskRead, before: [WorkspaceSnapshot], display: DisplayContext,
                      ticket: WindowMutationContext.Ticket) async throws(Failure)
        -> (moved: Int, refused: [WindowRef], constrained: Int, marker: Int?) {
        let touched = Set(before.map(\.key.display))
        let learning = before.map { _ in LearningEdits() }
        /// What the command did to each display's group, for Undo to take back.
        func changes(watching: Bool) -> [WorkspaceChange] {
            zip(before, learning).map { snapshot, learning in
                let members = watching ? splitWatcher.workspaceStore[snapshot.key]?.group.map(\.window) ?? [] : []
                return splitWatcher.change(since: snapshot, members: members, learning: learning)
            }
        }
        splitWatcher.beginOwnMove()
        defer { splitWatcher.endOwnMove() }
        let group = moves.map { (window: desk.windows[$0.window].window, goal: $0.goal) }
        for (snapshot, learning) in zip(before, learning) {
            splitWatcher.relinquish(snapshot.key.display, windows: group.map(\.window), recording: learning)
        }
        let result = await windows.moveTogetherDetailed(group, primaryHeight: ticket.topology.primaryHeight,
                                                        duration: model.glideSeconds)
        if result.undone {
            for change in changes(watching: false) { splitWatcher.putBack(change) }
            throw Self.tileUndone
        }
        guard windows.mutationContext.isCurrent(ticket, on: touched, refreshSpaces: true) else {
            if let batch = result.batch, await !keep(changes(watching: false), with: batch) { throw Self.tileUndone }
            throw failure(ticket, on: display, reason: "Display or Space changed before every window was moved")
        }
        var frames = desk.windows.map(\.frame)
        for (move, landed) in zip(moves, result.landed) {
            if let landed { frames[move.window] = landed }
        }
        for (snapshot, learning) in zip(before, learning) {
            splitWatcher.recordLearning(on: snapshot.key.display, in: learning) {
                watchArrangement(desk, frames: frames, on: snapshot.key.display)
            }
        }
        if let batch = result.batch, await !keep(changes(watching: true), with: batch) { throw Self.tileUndone }
        let refused = zip(group, result.landed).filter { $1 == nil }.map(\.0.window)
        let constrained = zip(group, result.landed).filter { move, landed in landed.map { !WindowPlace.matches($0, move.goal) } ?? false }
        return (group.count - refused.count, refused, constrained.count, result.undoMarker)
    }

    /// Automatic tiling takes the display as it now stands, without learning it: an arrangement brought back isn't an
    /// adjustment. Windows that aren't side by side are left to the re-arm that follows every move.
    private func watchArrangement(_ desk: DeskRead, frames: [CGRect], on key: String) {
        guard let display = displays.displays.first(where: { $0.id.storageKey == key }) else { return }
        let excluded = model.settings.tilingExcludedBundleIDs
        let group: ManagedWindowGroup = zip(desk.windows, frames).compactMap { entry, frame in
            guard !excluded.contains(entry.window.bundleID ?? ""),
                  DisplayResolver.display(containing: frame, in: displays.displays)?.id == display.id else { return nil }
            return (entry.window, frame)
        }
        guard group.count > 1, case .success = SplitLearner.learn(
            group.map { ($0.window.bundleID, $0.frame) },
            usable: GridGeometry.usableFrame(display.visibleFrame, profile: display.profile), gap: display.profile.gap) else { return }
        splitWatcher.watch(group, display: display)
    }

    private func finish(_ report: ArrangeReport, marker: Int?, note: String, source: CommandSource) -> CommandResult {
        let name = { (bundleID: String) in ExcludedAppsPane.name(for: bundleID) }
        if let display = displays.displays.inUse {
            var event = HelpEvent.windowless(.arranged(report, reasons: report.reasons(appName: name)), source: source, display: display)
            event.undoMarker = marker
            onEvent?(event)
        }
        return CommandResult(ok: report.placed > 0 || report.skips.isEmpty, message: report.message(appName: name) + note)
    }

    private static func runningApps() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }
}
