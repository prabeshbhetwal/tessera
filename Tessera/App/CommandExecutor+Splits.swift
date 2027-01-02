import AppKit
import TesseraCore

/// Learned splits (spec: Tile reuses a remembered arrangement): choosing Tile's frames, watching the result for
/// hand adjustments, and the Remember Split command.
extension CommandExecutor {
    /// The display `selector` names and the visible windows on it. `.current` is the front window's display; with
    /// no front window (desktop or Tessera in front) the display under the cursor.
    func windowsOnDisplay(_ selector: DisplaySelector) async throws(Failure)
        -> (display: DisplayContext, found: [(window: WindowRef, frame: CGRect)]) {
        let (display, found, _) = try await windowsOnDisplayCounted(selector)
        return (display, found)
    }

    /// `windowsOnDisplay`, plus how many apps were skipped because their windows couldn't be read. `resolved` hears which
    /// display it is before the windows are read.
    func windowsOnDisplayCounted(_ selector: DisplaySelector, includeCovered: Bool = false,
                                 resolved: (DisplayContext) -> Void = { _ in }) async throws(Failure)
        -> (display: DisplayContext, found: [(window: WindowRef, frame: CGRect)], skipped: Int) {
        guard Permissions.isAccessibilityTrusted else {
            throw Failure(message: "Tessera needs Accessibility permission to move windows")
        }
        let front = await windows.frontmostWindow()
        let frontFrame: CGRect? = if let front { await windows.frame(of: front) } else { nil }
        let display = try resolve(selector == .current && frontFrame == nil ? .cursor : selector, windowFrame: frontFrame)
        resolved(display)
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        let read = await windows.visibleWindowsCounted(
            on: display.frame, primaryHeight: ticket.topology.primaryHeight, excluding: model.settings.tilingExcludedBundleIDs,
            includeCovered: includeCovered)
        let (found, skipped) = (read.found, read.skipped)
        // The windows were read on the Space and display layout the command started on, or not at all.
        guard windows.mutationContext.isCurrent(ticket, on: [display.id.storageKey], refreshSpaces: true),
              displays.displays.contains(display) else { throw failure(ticket, on: display, reason: WindowService.changedMessage) }
        return (display, found, skipped)
    }

    /// Saves how the windows on the display are arranged now, then watches them; Tile reuses the split.
    /// With one window on the display, saves that app's last-window layout on this display so closing neighbours,
    /// opening alone and Tile All Windows all use the same preference.
    func rememberSplit(_ selector: DisplaySelector) async throws(Failure) -> CommandResult {
        let (display, found, skipped) = try await windowsOnDisplayCounted(selector)
        try requireSettingsEditable()
        if found.count == 1, let entry = found.first {
            let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
            let complete = await windows.visibleWindowsCounted(
                on: display.frame, primaryHeight: ticket.topology.primaryHeight,
                excluding: model.settings.tilingExcludedBundleIDs, includeCovered: true)
            guard windows.mutationContext.isCurrent(ticket, on: [display.id.storageKey], refreshSpaces: true),
                  displays.displays.contains(display) else {
                throw failure(ticket, on: display, reason: WindowService.changedMessage)
            }
            try requireSettingsEditable()
            guard skipped == 0, complete.skipped == 0 else {
                throw Failure(message: "Tessera couldn’t read every window on this display; try again")
            }
            guard !complete.found.isEmpty else {
                throw Failure(message: SplitRejection.noWindows.message)
            }
            guard complete.found.count == 1, let verified = complete.found.first, verified.window == entry.window else {
                throw Failure(message: complete.found.count > 1 ? SplitRejection.overlap.message : WindowService.changedMessage)
            }
            guard !display.id.hasTransientStorageKey else {
                throw Failure(message: SplitRejection.ambiguousDisplay.message)
            }
            guard let app = verified.window.bundleID, SoloLayout.isValidKey(app) else {
                throw Failure(message: "Tessera can’t remember a layout for an app without an identifier")
            }
            var next = model.settings
            guard next.rememberSolo(verified.frame, for: app, on: display) else {
                throw Failure(message: "Move the window into the usable area of this display and try again.")
            }
            try beginChanges()
            let key = SplitKey([verified], on: display)
            splitWatcher.stopSolo(on: key.display)
            splitWatcher.watchers[key.display]?.stop()
            splitWatcher.setLearning(true, for: key)
            model.settings = next
            splitWatcher.armSoon()
            return CommandResult(ok: true, message: "Remembered split · \(SplitLabel.apps(key)) · "
                + SplitLabel.display(key, displays: [display]))
        }
        try beginChanges()
        let context = windows.mutationContext, ticket = WindowMutationScope.ticket ?? context.capture()
        switch splitWatcher.save(found, display: display) {
        case let .failure(rejection):
            throw Failure(message: rejection.message)
        case let .success((key, _)):
            // Saving changes the display's layout, which retires the ticket the watch and its choice need.
            let saved = context.acceptingLayoutChange(ticket, on: [display.id.storageKey]) ?? ticket
            WindowMutationScope.$ticket.withValue(saved) { _ = splitWatcher.watch(found, display: display, learns: true) }
            return CommandResult(ok: true, message: "Remembered split · \(SplitLabel.apps(key)) · "
                + SplitLabel.display(key, displays: [display]))
        }
    }

    /// Forgets the learned split for the apps on the display now, or the app's last-window preference when alone.
    func forgetSplit(_ selector: DisplaySelector, source: CommandSource) async throws(Failure) -> CommandResult {
        let (display, found, skipped) = try await windowsOnDisplayCounted(selector)
        try requireSettingsEditable()
        if found.count == 1, let entry = found.first {
            let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
            let complete = await windows.visibleWindowsCounted(
                on: display.frame, primaryHeight: ticket.topology.primaryHeight,
                excluding: model.settings.tilingExcludedBundleIDs, includeCovered: true)
            guard windows.mutationContext.isCurrent(ticket, on: [display.id.storageKey], refreshSpaces: true),
                  displays.displays.contains(display) else {
                throw failure(ticket, on: display, reason: WindowService.changedMessage)
            }
            try requireSettingsEditable()
            guard skipped == 0, complete.skipped == 0 else {
                throw Failure(message: "Tessera couldn’t read every window on this display; try again")
            }
            guard complete.found.contains(where: { $0.window == entry.window }) else {
                throw failure(ticket, on: display, reason: WindowService.changedMessage)
            }
            if complete.found.count == 1, let verified = complete.found.first,
               let app = verified.window.bundleID, SoloLayout.isValidKey(app) {
                let key = SplitKey([verified], on: display)
                let hadSolo = model.settings.hasSoloPreference(for: app, on: display)
                let previous = SplitMemory.lookup(key, in: model.settings.learnedSplits)
                guard hadSolo || previous != nil else {
                    throw Failure(message: "No split for these apps")
                }
                try beginChanges()
                splitWatcher.cancelLearning(on: key.display)
                splitWatcher.stopSolo(on: key.display)
                splitWatcher.setLearning(true, for: key)
                var next = model.settings
                next.forgetSolo(app, on: display)
                model.settings = next
                splitWatcher.armSoon()
                return CommandResult(ok: true, message: "Forgot split · \(SplitLabel.apps(key))")
            }
            guard complete.found.count > 1, model.settings.tileIncludesCoveredWindows else {
                throw Failure(message: "No split for these apps")
            }
            let group = complete.found
            let key = SplitKey(group, on: display)
            guard let previous = SplitMemory.lookup(key, in: model.settings.learnedSplits) else {
                throw Failure(message: "No split for these apps")
            }
            try beginChanges()
            splitWatcher.cancelLearning(on: key.display)
            model.settings.learnedSplits = SplitMemory.forget(key, in: model.settings.learnedSplits)
            splitWatcher.armSoon()
            onEvent?(.make(kind: .splitForgotten, source: source, display: display,
                           group: onScreenOrder(group, portrait: display.range.isPortrait), split: nil,
                           previous: previous))
            return CommandResult(ok: true, message: "Forgot split · \(SplitLabel.apps(key))")
        }
        let key = SplitKey(found, on: display)
        guard let previous = SplitMemory.lookup(key, in: model.settings.learnedSplits) else {
            throw Failure(message: "No split for these apps")
        }
        try beginChanges()
        // A learn still pending from an earlier adjustment must not re-save the split just forgotten.
        splitWatcher.cancelLearning(on: key.display)
        model.settings.learnedSplits = SplitMemory.forget(key, in: model.settings.learnedSplits)
        splitWatcher.armSoon()
        onEvent?(.make(kind: .splitForgotten, source: source, display: display,
                       group: onScreenOrder(found, portrait: display.range.isPortrait), split: nil,
                       previous: previous))
        return CommandResult(ok: true, message: "Forgot split · \(SplitLabel.apps(key))")
    }

    /// Eligible windows on the display, including covered ones if enabled. Uses the display's learned split for those
    /// apps or arranges them in a line or a compact group. One ⌃⌥Z undoes the lot.
    /// `evenly` keeps the tiles the same size and its watch never learns, so the saved split survives.
    /// Run by `tile`.
    func runTile(_ selector: DisplaySelector, evenly: Bool, source: CommandSource) async throws(Failure) -> CommandResult {
        let (display, candidates, skipped): (DisplayContext, ManagedWindowGroup, Int)
        do {
            (display, candidates, skipped) = try await windowsOnDisplayCounted(
                selector, includeCovered: model.settings.tileIncludesCoveredWindows, resolved: { tileDisplay = $0 })
        } catch {
            // Undo has already spoken for this Tile, whatever else went wrong with its scan.
            throw tileScan?.calledOff == true ? Self.tileUndone : error
        }
        guard tileScan?.calledOff != true else { throw Self.tileUndone }
        tileScan = nil
        let found: [(window: WindowRef, frame: CGRect)]
        if source == .ring || source == .hotkey {
            guard interactivePlacementAllowed(source: source) else {
                throw Failure(message: "This app is excluded in Tessera settings")
            }
            let excluded = model.settings.tilingExcludedBundleIDs
            // The window scan suspended this command, so its exclusion snapshot may be stale.
            found = candidates.filter { !($0.window.bundleID.map(excluded.contains) ?? false) }
        } else {
            found = candidates
        }
        var restoreEvent: HelpEvent?
        if source == .coach {
            guard let request = CommandBridge.coachRequest, skipped == 0 else {
                throw Failure(message: "Tessera couldn’t verify all the windows described by the card")
            }
            let event = request.event
            guard event.stillMatches(SplitKey(found, on: display),
                                     windows: HelpEvent.windowIdentities(found.map(\.window))) else {
                throw Failure(message: "The windows described by the card have changed")
            }
            if request.action == .undoSplitChange {
                try requireSettingsEditable()
                restoreEvent = event
            }
        }
        let skippedNote = skipped > 0 ? " (\(skipped) skipped)" : ""
        guard !found.isEmpty else { throw Failure(message: "No windows to tile on this display" + skippedNote) }
        let ordered = onScreenOrder(found, portrait: display.range.isPortrait)
        // Check capacity before superseding a pending close or join. A Coach restore first reinstates the split.
        let prepared = restoreEvent == nil ? try prepareTile(ordered, on: display, evenly: evenly, skippedNote: skippedNote) : nil
        if case let .keepInPlace(appSpecific) = prepared?.solo, let entry = ordered.first {
            let lead = appSpecific ? "\(HelpEvent.appName(entry.window)) stays in place" : "Kept in place"
            return CommandResult(ok: true, message: lead + skippedNote + " · Tile Evenly to fill display")
        }
        let original = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        try beginChanges()
        let before = splitWatcher.snapshotWorkspace(display.id.storageKey, ticket: original)
        guard let ticket = splitWatcher.beginExplicitTile(on: display.id.storageKey, using: original, restoring: restoreEvent) else {
            throw failure(original, on: display, reason: "Display, Space or saved split changed; try again")
        }
        let tile: TilePlan
        if let prepared { tile = prepared }
        else { tile = try prepareTile(ordered, on: display, evenly: evenly, skippedNote: skippedNote) }
        do {
            return try await WindowMutationScope.$ticket.withValue(ticket) {
                try await tileOnDisplay(display, ordered: ordered, tile: tile, before: before,
                                        skippedNote: skippedNote, evenly: evenly, source: source)
            }
        } catch let error as Failure { throw error }
        catch { throw Failure(message: "Tiling interrupted; try again") }
    }

    private enum SoloTile: Equatable { case appPreference, displayDefault, keepInPlace(appSpecific: Bool) }
    private struct TilePlan {
        let slots: [CGRect]
        let plan: GroupTilingPlan?
        let solo: SoloTile?
    }

    private func prepareTile(_ ordered: ManagedWindowGroup, on display: DisplayContext, evenly: Bool, skippedNote: String)
        throws(Failure) -> TilePlan {
        if !evenly, ordered.count == 1, let entry = ordered.first {
            let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
            let policy = model.settings.effectiveSoloLayout(on: display)
            let app = entry.window.bundleID
            if let app, SoloLayout.isValidKey(app), policy.keepApps.contains(app) {
                return TilePlan(slots: [entry.frame], plan: nil, solo: .keepInPlace(appSpecific: true))
            }
            if let target = policy.appTarget(for: app, usable: usable) {
                return TilePlan(slots: [target], plan: nil, solo: .appPreference)
            }
            if policy.mode != .fill {
                if let target = policy.target(for: nil, current: entry.frame, usable: usable) {
                    return TilePlan(slots: [target], plan: nil, solo: .displayDefault)
                }
                return TilePlan(slots: [entry.frame], plan: nil, solo: .keepInPlace(appSpecific: false))
            }
        }
        if !evenly, let saved = model.settings.learnedFrames(for: ordered, display: display) {
            return TilePlan(slots: saved, plan: nil, solo: nil)
        }
        if let plan = GroupTiling.plan(for: ordered.map(\.frame), display: display, evenly: evenly) {
            return TilePlan(slots: plan.frames, plan: plan, solo: nil)
        }
        let capacity = GroupTiling.capacity(on: display)
        throw Failure(message: "Only \(capacity) of \(ordered.count) windows fit with this display’s group layout" + skippedNote)
    }

    /// `before` is the display's group as the Tile found it, for Undo to give back.
    private func tileOnDisplay(_ display: DisplayContext, ordered: ManagedWindowGroup, tile: TilePlan,
                               before: WorkspaceSnapshot, skippedNote: String, evenly: Bool, source: CommandSource) async throws(Failure)
        -> CommandResult {
        let (slots, plan, solo) = (tile.slots, tile.plan, tile.solo)
        let learning = LearningEdits()
        if case let .keepInPlace(appSpecific) = solo, let entry = ordered.first {
            let lead = appSpecific ? "\(HelpEvent.appName(entry.window)) stays in place" : "Kept in place"
            return CommandResult(ok: true, message: lead + skippedNote + " · Tile Evenly to fill display")
        }
        let groupGrid = plan.flatMap { $0.isGrid
            ? HelpEvent.GroupGrid(columns: $0.columns, rows: $0.rows, usesFullHeightSide: $0.usesFullHeightSide) : nil }
        let learned = plan == nil && (solo == nil || solo == .appPreference)
        let alreadyThere = learned && zip(ordered, slots).allSatisfy { Self.sameFrame($0.frame, $1) }
        splitWatcher.beginOwnMove()
        defer { splitWatcher.endOwnMove() }
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        let landed: [CGRect?]
        let undoMarker: Int?
        let batch: Int?
        let constrained: Int
        if let plan {
            // Verify the whole arrangement before replacing the old group and its reservations.
            let result = await movePlannedTiles(ordered, plan: plan, display: display, source: source, ticket: ticket,
                                                learning: learning)
            landed = result.landed
            (undoMarker, batch) = (result.undoMarker, result.batch)
            constrained = 0
            if result.undone {
                splitWatcher.putBack(splitWatcher.change(since: before, members: [], learning: learning))
                throw Self.tileUndone
            }
            guard windows.mutationContext.isCurrent(ticket, on: [display.id.storageKey], refreshSpaces: true) else {
                throw await stoppedTile(batch, on: display, since: before, learning: learning, ticket: ticket)
            }
            guard landed.allSatisfy({ $0 != nil }) else {
                splitWatcher.resumeInterrupted([before], ticket: ticket)
                throw Failure(message: "Couldn’t fit all \(ordered.count) windows in this display’s group layout"
                              + (undoMarker == nil ? "" : " · Undo to put them back") + skippedNote)
            }
        } else {
            splitWatcher.relinquish(display.id.storageKey, windows: ordered.map(\.window), recording: learning)
            let result = await moveTileWindows(ordered, slots: slots, display: display, source: source, ticket: ticket)
            if result.undone {
                splitWatcher.putBack(splitWatcher.change(since: before, members: [], learning: learning))
                throw Self.tileUndone
            }
            (landed, undoMarker, batch, constrained) = (result.landed, result.undoMarker, result.batch, result.constrained)
        }
        // A refused correction may have moved the window part way. Only arm close recovery from known frames.
        var observed = landed
        for index in ordered.indices where observed[index] == nil {
            observed[index] = await windows.frame(of: ordered[index].window)
        }
        guard windows.mutationContext.isCurrent(ticket, on: [display.id.storageKey], refreshSpaces: true) else {
            throw await stoppedTile(batch, on: display, since: before, learning: learning, ticket: ticket)
        }
        let n = ordered.count
        let placed: ManagedWindowGroup = zip(ordered, observed).compactMap { entry, frame in
            frame.map { (entry.window, $0) }
        }
        if placed.count == n {
            if placed.count > 1 {
                splitWatcher.recordLearning(on: before.key.display, in: learning) { splitWatcher.watch(placed, display: display, learns: !evenly) }
            } else {
                splitWatcher.watchers[display.id.storageKey]?.stop()
                if let entry = placed.first {
                    splitWatcher.recordLearning(on: before.key.display, in: learning) {
                        splitWatcher.setLearning(!evenly, for: SplitKey([entry], on: display))
                    }
                }
            }
        }
        let change = splitWatcher.change(since: before,
                                         members: splitWatcher.workspaceStore[before.key]?.group.map(\.window) ?? [],
                                         learning: learning)
        if let batch {
            guard await keep(change, with: batch) else { throw Self.tileUndone }
        } else {
            splitWatcher.forgetRepeatedChoice(change)
        }
        let unfitted = WindowService.unfittedIndices(goals: slots, landed: observed, exact: groupGrid != nil)
        let stuck = ordered.indices.filter { landed[$0] == nil || unfitted.contains($0) }
        let moved = n - stuck.count
        let splitKey = SplitKey(ordered, on: display)
        let split = SplitMemory.lookup(splitKey, in: model.settings.learnedSplits)
        if learned, moved > 0, split != nil { splitWatcher.usedSplit(splitKey) }
        let kind: HelpEventKind = if moved < n {
            .tilePartial(moved: moved, total: n,
                         stuck: stuck.map { HelpEvent.appName(ordered[$0].window) })
        } else if evenly {
            .tiledEvenly(hasSplit: n == 1
                ? model.settings.hasSoloPreference(for: ordered[0].window.bundleID, on: display)
                : split != nil)
        } else if let solo {
            .lastWindow(app: HelpEvent.appName(ordered[0].window), personalised: solo == .appPreference)
        } else {
            .tiled(usedSplit: learned)
        }
        // A split that restores its own order can land the windows in a different order from `ordered`.
        let after = onScreenOrder(placed, portrait: display.range.isPortrait)
        onEvent?(.make(kind: kind, source: source, display: display, group: after, split: split, previous: nil,
                       undoMarker: undoMarker, groupGrid: groupGrid))
        if alreadyThere, moved == n {
            return CommandResult(ok: true, message: solo == .appPreference
                ? "Already in your split · Tile Evenly to fill display"
                : "Already in your split · Tile Evenly for equal shares")
        }
        let message = (moved == n ? "Tiled \(n) window\(n == 1 ? "" : "s")" : "Tiled \(moved) of \(n) windows") + skippedNote
            + (learned ? " · your split" : evenly ? " evenly" : "")
            + (groupGrid.map { " · \($0.columns) × \($0.rows)" } ?? "")
            + (constrained > 0 ? " · \(constrained) kept \(constrained == 1 ? "its" : "their") own size" : "")
        return CommandResult(ok: moved > 0, message: message)
    }

    private func movePlannedTiles(_ ordered: ManagedWindowGroup, plan: GroupTilingPlan, display: DisplayContext,
                                  source: CommandSource, ticket: WindowMutationContext.Ticket,
                                  learning: LearningEdits) async -> GroupMoveResult {
        guard ordered.allSatisfy({ interactivePlacementAllowed(source: source, window: $0.window) }) else {
            return GroupMoveResult(landed: Array(repeating: nil, count: ordered.count), undoMarker: nil, outcome: .refused,
                                   usedFallback: false)
        }
        return await windows.moveTogetherDetailed(
            zip(ordered, plan.frames).map { (window: $0.window, goal: $1) },
            primaryHeight: ticket.topology.primaryHeight, duration: model.glideSeconds,
            rollbackDuration: model.rollbackSeconds,
            gap: plan.isGrid ? nil : display.profile.gap,
            minimumTileSize: GroupTiling.minimumTileSize(on: display),
            undoingIfRefused: ordered.map(\.frame), requiringExactLandings: plan.isGrid, tileOn: display.id.storageKey,
            publish: { [weak self] verified, commit in
                commit.publish { claim in
                    guard let self, self.displays.displays.contains(display),
                          self.windows.mutationContext.isCurrent(ticket, on: [display.id.storageKey], refreshSpaces: true),
                          ordered.allSatisfy({ self.interactivePlacementAllowed(source: source, window: $0.window) }),
                          GroupTiling.preservesMinimumTileSize(verified, on: display),
                          claim() else { return false }
                    self.splitWatcher.relinquish(display.id.storageKey, windows: ordered.map(\.window), recording: learning)
                    return true
                }
            })
    }

    private func moveTileWindows(_ ordered: ManagedWindowGroup, slots: [CGRect], display: DisplayContext,
                                 source: CommandSource, ticket: WindowMutationContext.Ticket) async
        -> (landed: [CGRect?], undoMarker: Int?, batch: Int?, constrained: Int, undone: Bool) {
        let batch = await windows.newBatch(tileOn: display.id.storageKey)
        // Start together so the windows glide at the same time, and keep all corrections in the same undo step.
        let outcomes = await withTaskGroup(of: (Int, ApplyResult).self) { group in
            for (index, (entry, slot)) in zip(ordered, slots).enumerated() {
                group.addTask {
                    (index, await self.place(entry.window, current: entry.frame, goal: slot, batch: batch, manual: false, source: source))
                }
            }
            var results = [ApplyResult](repeating: .superseded, count: ordered.count)
            for await (index, result) in group { results[index] = result }
            return results
        }
        let landed = await windows.follow(zip(ordered, slots).map { (window: $0.window, goal: $1) },
                                          landed: outcomes.map(\.landed), gap: display.profile.gap,
                                          primaryHeight: ticket.topology.primaryHeight, duration: model.glideSeconds,
                                          batch: batch)
        let finished = await windows.finishBatch(batch)
        return (landed, finished.undoMarker, finished.recorded ? batch : nil, outcomes.filter(\.constrained).count, finished.cancelled)
    }
}
