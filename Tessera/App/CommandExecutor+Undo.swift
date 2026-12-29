import AppKit
import TesseraCore

/// Latest auto-tiled app eligible for the dynamic menu bar action (`Undo and Don’t Auto-Tile <App>`).
struct LastAutoTileAction: Equatable {
    let bundleID: String
    let appName: String
    let undoMarker: Int
}

/// ⌃⌥Z, and the menu bar's Undo and Don’t Auto-Tile.
extension CommandExecutor {
    struct TileScan {
        var calledOff = false
        /// What Undo reports as stopped.
        let command: HelpEvent.StoppedCommand
        /// `manualPlacements` when the Tile began.
        let placements: Int
    }

    /// Runs a Tile, and journals why when it stops early. When Undo stopped it, that entry is Undo's.
    func tile(_ selector: DisplaySelector, evenly: Bool, source: CommandSource) async throws(Failure) -> CommandResult {
        let display = DisplayResolver.resolve(selector, displays: displays.displays, windowFrame: nil, cursor: NSEvent.mouseLocation)
        return try await arranging(.tile, on: display, source: source) { () async throws(Failure) in
            try await runTile(selector, evenly: evenly, source: source)
        }
    }

    /// Runs one command that arranges many windows at a time: a Tile, a named layout or Restore My Desk.
    func arranging(_ command: HelpEvent.StoppedCommand, on display: DisplayContext?, source: CommandSource,
                   _ body: () async throws(Failure) -> CommandResult) async throws(Failure) -> CommandResult {
        guard !tiling else { throw Failure(message: "Already tiling") }
        let began = Date()
        tiling = true
        tileScan = TileScan(command: command, placements: manualPlacements)
        tileDisplay = display
        defer { tiling = false; tileScan = nil; tileDisplay = nil }
        do { return try await body() } catch {
            if error.cause != .undone { reportStop(command, error.stopReason, on: tileDisplay, began: began, source: source) }
            throw error
        }
    }

    /// Returns what to say besides "Undone": which windows did not go back, or nil when all of them did.
    @discardableResult
    func undoLast(expectedMarker: Int? = nil, expectedDisplay: String? = nil) async throws(Failure) -> String? {
        try beginChanges()
        let began = Date()
        if expectedMarker == nil, callOffDrop() || callOffTileScan() { return nil }
        releaseDrop()
        // A press that has to wait still means the moves made before it, not one made while it waited.
        let ceiling: Int? = if undoing { await windows.nextGeneration } else { nil }
        if undoing { await withCheckedContinuation { undoWaiters.append($0) } } else { undoing = true }
        // `undoing` stays set while it passes to the next in line, so no later Undo can slip in between.
        defer { if undoWaiters.isEmpty { undoing = false } else { undoWaiters.removeFirst().resume() } }
        if expectedMarker == nil {
            splitWatcher.undoSupersedesRecovery()
            splitWatcher.cancelPendingWork(includingLooks: false)
        }
        // The Undo before this one retired the ticket this command began with. Only a card is bound to its own.
        let context = windows.mutationContext
        let ticket = expectedDisplay == nil ? context.capture() : WindowMutationScope.ticket ?? context.capture()
        // Bracketed so the restore is never read as a hand adjustment; its end re-arms the watchers.
        splitWatcher.beginOwnMove()
        defer { splitWatcher.endOwnMove() }
        // Apps excluded since the move are left alone: no command moves an excluded app's windows.
        let result = await WindowMutationScope.$ticket.withValue(ticket) {
            await windows.undoLastWithFrames(excluding: Set(model.settings.excludedBundleIDs), expectedMarker: expectedMarker,
                                             expectedDisplay: expectedDisplay, startedBy: ceiling)
        }
        // Only the displays Undo touched: a pending look elsewhere (an app still opening) carries on. A display that a
        // newer command took while the frames were going back is that command's.
        let epochs = context.snapshot().layoutEpochs
        let isOurs = { (key: String) in ticket.layoutEpochs[key, default: 0] == epochs[key, default: 0] }
        let touched = Set(result.frames.compactMap { frame in
            displays.displays.display(at: CGPoint(x: frame.midX, y: frame.midY))?.id.storageKey
        }).filter(isOurs)
        if !touched.isEmpty {
            context.supersedeLayouts(on: touched)
            for key in touched { splitWatcher.workspaceStore.setFocusPaused(false, at: splitWatcher.workspaceKey(key)) }
            if expectedMarker != nil { splitWatcher.explicitLayout(on: touched, ticket: context.capture()) }
        }
        if var changes = result.changes {
            // Learning first: it says for itself whether anyone has chosen since, whoever has the display now.
            for change in changes.workspaces { splitWatcher.restoreLearning(change) }
            // A group with a window that a newer command has taken is that command's now.
            changes.workspaces.removeAll { change in
                !isOurs(change.before.key.display) || change.members.contains(where: result.overtaken.contains)
            }
            takeBack(changes)
        }
        switch result.outcome {
        case .restored:
            lastAutoTileAction = nil
            reportUndo(result)
            let left = result.refused + result.overtaken
            guard let first = left.first else { return nil }
            return "Undone · \(left.count == 1 ? "\(HelpEvent.appName(first)) wasn’t" : "\(left.count) windows weren’t") moved back"
        case .nothing:
            throw Failure(message: expectedMarker == nil ? "Nothing to undo" : "The move described by the card is no longer available to undo")
        case let .refused(window):
            throw stoppedUndo(Failure(message: "Couldn’t restore \(HelpEvent.appName(window))"), result, began: began)
        case .overtaken: throw stoppedUndo(.overtaken, result, began: began)
        case .changed: throw stoppedUndo(Failure(message: WindowService.changedMessage), result, began: began)
        case .layoutChanged: throw stoppedUndo(Failure(message: WindowService.layoutChangedMessage), result, began: began)
        }
    }

    /// Takes back what an undone command changed besides frames, leaving anything a newer edit has replaced.
    func takeBack(_ changes: UndoStepChanges) {
        for change in changes.workspaces { splitWatcher.putBack(change) }
        if let desk = changes.desk { model.restoredDesk = desk.before }
        guard let split = changes.split, !model.isReplacingSettings,
              let splits = split.reverted(in: model.settings.learnedSplits) else { return }
        splitWatcher.cancelLearning(on: split.key.display)
        model.learn(splits)
    }

    /// A Tile that is still reading windows has nothing to put back yet, but it is the latest command unless a window
    /// was placed since. True when this Undo has called it off; the step before it stays for the next.
    private func callOffTileScan() -> Bool {
        guard let scan = tileScan, !scan.calledOff, scan.placements == manualPlacements else { return false }
        tileScan?.calledOff = true
        // Now, not when the scan ends: whatever happens until then is newer.
        reportStop(scan.command, .undone, on: tileDisplay ?? displays.displays.display(at: NSEvent.mouseLocation), source: .coach)
        return true
    }

    /// Undo is the newer command here, and reports for itself.
    static let tileUndone = Failure(message: "Tile undone", cause: .undone)

    /// Leaves what the Tile did to the group with its undo step. When Undo has already taken that step, takes the rest
    /// back here and returns false.
    func keep(_ changes: WorkspaceChange..., with batch: Int) async -> Bool { await keep(changes, with: batch) }

    func keep(_ changes: [WorkspaceChange], desk: DeskStep? = nil, with batch: Int) async -> Bool {
        if await windows.attach(UndoStepChanges(workspaces: changes, desk: desk), toBatch: batch) { return true }
        for change in changes { splitWatcher.putBack(change) }
        return false
    }

    /// Why a Tile stopped once its windows had moved: Undo took it back, a newer command has the display, or it changed.
    func stoppedTile(_ batch: Int?, on display: DisplayContext, since before: WorkspaceSnapshot,
                     learning: LearningEdits, ticket: WindowMutationContext.Ticket) async -> Failure {
        if let batch, await !keep(splitWatcher.change(since: before, members: [], learning: learning), with: batch) {
            return Self.tileUndone
        }
        return failure(ticket, on: display, reason: "Layout changed during tiling")
    }

    // MARK: - Undo and Don’t Auto-Tile

    /// Returns the active auto-tile action only while its undo marker still matches the latest undoable step
    /// and the app has not already been excluded.
    func activeAutoTileAction() async -> LastAutoTileAction? {
        guard let action = lastAutoTileAction else { return nil }
        guard !model.settings.tilingExcludedBundleIDs.contains(action.bundleID) else {
            lastAutoTileAction = nil
            return nil
        }
        guard await windows.latestUndoMarker == action.undoMarker else {
            lastAutoTileAction = nil
            return nil
        }
        return action
    }

    func recordAutoTile(bundleID: String, appName: String, undoMarker: Int) {
        guard !model.settings.tilingExcludedBundleIDs.contains(bundleID) else { return }
        lastAutoTileAction = LastAutoTileAction(bundleID: bundleID, appName: appName, undoMarker: undoMarker)
    }

    /// Executes `Command.undoAndSkipAutoTile`: undoes the move with any split it learned, and skips auto-tiling `bundleID`.
    func undoAndSkipAutoTile(bundleID: String, appName: String?, expectedMarker: Int?) async throws(Failure) -> CommandResult {
        try requireSettingsEditable()
        var undone: String? = "Undone"
        do {
            if let note = try await undoLast(expectedMarker: expectedMarker) { undone = note }
        } catch {
            // The move is a newer command's now, but the choice for the app still stands.
            guard error.superseded else { throw error }
            undone = nil
        }
        if !model.settings.autoTileExcludedBundleIDs.contains(bundleID) {
            model.settings.autoTileExcludedBundleIDs.append(bundleID)
        }
        splitWatcher.excludeFromAutoTiling(bundleID)
        let resolvedName = appName ?? ExcludedAppsPane.name(for: bundleID)
        return CommandResult(ok: true, message: [undone, "\(resolvedName) won’t be auto-tiled"].compactMap { $0 }.joined(separator: " · "))
    }
}
