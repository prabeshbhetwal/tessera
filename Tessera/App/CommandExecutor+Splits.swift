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

    /// `windowsOnDisplay`, plus how many apps were skipped because their windows couldn't be read.
    func windowsOnDisplayCounted(_ selector: DisplaySelector, includeCovered: Bool = false) async throws(Failure)
        -> (display: DisplayContext, found: [(window: WindowRef, frame: CGRect)], skipped: Int) {
        guard Permissions.isAccessibilityTrusted else {
            throw Failure(message: "Tessera needs Accessibility permission to move windows")
        }
        let front = await windows.frontmostWindow()
        let frontFrame: CGRect? = if let front { await windows.frame(of: front) } else { nil }
        let display = try resolve(selector == .current && frontFrame == nil ? .cursor : selector, windowFrame: frontFrame)
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        let read = await windows.visibleWindowsCounted(
            on: display.frame, primaryHeight: DisplayService.primaryHeight, excluding: Set(model.settings.excludedBundleIDs),
            includeCovered: includeCovered)
        let (found, skipped) = (read.found, read.skipped)
        // The windows were read on the Space and display layout the command started on, or not at all.
        guard windows.mutationContext.isCurrent(ticket, on: [display.id.storageKey], refreshSpaces: true),
              displays.displays.contains(display) else { throw Failure(message: "Display or Space changed; try again") }
        return (display, found, skipped)
    }

    /// The frames Tile gives `ordered`: the remembered split for these apps on this display when there is one that
    /// fits, otherwise equal tiles.
    func splitFrames(for ordered: [(window: WindowRef, frame: CGRect)], display: DisplayContext)
        -> (frames: [CGRect], learned: Bool) {
        if let frames = model.settings.learnedFrames(for: ordered, display: display) { return (frames, true) }
        return (GridGeometry.tiles(ordered.count, display: display), false)
    }

    /// Saves how the windows on the display are arranged now, then watches them; Tile reuses the split.
    func rememberSplit(_ selector: DisplaySelector) async throws(Failure) -> CommandResult {
        let (display, found) = try await windowsOnDisplay(selector)
        try requireSettingsEditable()
        switch splitWatcher.save(found, display: display) {
        case let .failure(rejection):
            throw Failure(message: rejection.message)
        case let .success((key, _)):
            splitWatcher.watch(found, display: display)
            return CommandResult(ok: true, message: "Remembered split · \(SplitLabel.apps(key)) · "
                + SplitLabel.display(key, displays: [display]))
        }
    }

    /// Forgets the learned split for the apps on the display now.
    func forgetSplit(_ selector: DisplaySelector, source: CommandSource) async throws(Failure) -> CommandResult {
        let (display, found) = try await windowsOnDisplay(selector)
        try requireSettingsEditable()
        let key = SplitKey(found, on: display)
        guard let previous = SplitMemory.lookup(key, in: model.settings.learnedSplits) else {
            throw Failure(message: "No split for these apps")
        }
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
    /// apps or gives each window an equal share. Windows keep their left-to-right order
    /// (top-to-bottom on a portrait display) unless the split restores its own. One ⌃⌥Z undoes the lot.
    /// `evenly` always uses equal shares and its watch never learns, so the learned split survives for the next Tile.
    func tile(_ selector: DisplaySelector, evenly: Bool, source: CommandSource) async throws(Failure) -> CommandResult {
        guard !tiling else { throw Failure(message: "Already tiling") }
        tiling = true
        defer { tiling = false }
        let (display, candidates, skipped) = try await windowsOnDisplayCounted(
            selector, includeCovered: model.settings.tileIncludesCoveredWindows)
        let found: [(window: WindowRef, frame: CGRect)]
        if source == .ring || source == .hotkey {
            guard interactivePlacementAllowed(source: source) else {
                throw Failure(message: "This app is excluded in Tessera settings")
            }
            let excluded = Set(model.settings.excludedBundleIDs)
            // The window scan suspended this command, so its exclusion snapshot may be stale.
            found = candidates.filter { !($0.window.bundleID.map(excluded.contains) ?? false) }
        } else {
            found = candidates
        }
        var restoredMemory: [LearnedSplit]?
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
                guard let memory = event.restoringPreviousSplit(in: model.settings.learnedSplits) else {
                    throw Failure(message: "The saved split described by the card has changed")
                }
                restoredMemory = memory
            }
        }
        let skippedNote = skipped > 0 ? " (\(skipped) skipped)" : ""
        guard !found.isEmpty else { throw Failure(message: "No windows to tile on this display" + skippedNote) }
        // Tile supersedes automatic split work on this display: queued fills and joins there are dropped.
        let original = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        guard let ticket = windows.mutationContext.overridingLayouts(original, on: [display.id.storageKey]) else {
            throw Failure(message: "Display or Space changed; try again")
        }
        splitWatcher.explicitLayout(on: [display.id.storageKey], ticket: ticket)
        if let restoredMemory { model.settings.learnedSplits = restoredMemory }
        splitWatcher.relinquish([display.id.storageKey], windows: found.map(\.window))
        do {
            return try await WindowMutationScope.$ticket.withValue(ticket) {
                try await tileOnDisplay(display, found: found, skippedNote: skippedNote, evenly: evenly, source: source)
            }
        } catch let error as Failure { throw error }
        catch { throw Failure(message: "Tiling interrupted; try again") }
    }

    private func tileOnDisplay(_ display: DisplayContext, found: [(window: WindowRef, frame: CGRect)],
                               skippedNote: String, evenly: Bool, source: CommandSource) async throws(Failure)
        -> CommandResult {
        let portrait = display.range.isPortrait
        let ordered = onScreenOrder(found, portrait: portrait)
        let (slots, learned) = evenly
            ? (GridGeometry.tiles(ordered.count, display: display), false)
            : splitFrames(for: ordered, display: display)
        // The windows already sit in their split: say so, rather than "Tiled" with nothing moving.
        let alreadyThere = learned && zip(ordered, slots).allSatisfy { Self.sameFrame($0.frame, $1) }
        // All at once, so with a snap speed set the windows glide together instead of one after another.
        splitWatcher.beginOwnMove()
        defer { splitWatcher.endOwnMove() }
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        let batch = await windows.newBatch()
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
        // A window that lands short of its slot (System Settings keeps its width) pulls its neighbours along: no hole.
        let landed = await windows.follow(zip(ordered, slots).map { (window: $0.window, goal: $1) },
                                          landed: outcomes.map(\.landed), gap: display.profile.gap,
                                          primaryHeight: ticket.topology.primaryHeight, duration: model.glideSeconds,
                                          batch: batch)
        // ⌃⌥Z pressed mid-Tile already put the windows back; report that, not a Tile result.
        let (undoMarker, undone) = await windows.finishBatch(batch)  // one ⌃⌥Z puts every tiled window back
        if undone { throw Failure(message: "Tile undone") }
        // A refused correction may have moved the window part way. Only arm close recovery from known frames.
        var observed = landed
        for index in ordered.indices where observed[index] == nil {
            observed[index] = await windows.frame(of: ordered[index].window)
        }
        guard windows.mutationContext.isCurrent(ticket, on: [display.id.storageKey], refreshSpaces: true) else {
            throw Failure(message: "Layout changed during tiling")
        }
        let constrained = outcomes.filter(\.constrained).count
        let n = ordered.count
        let placed: ManagedWindowGroup = zip(ordered, observed).compactMap { entry, frame in
            frame.map { (entry.window, $0) }
        }
        if placed.count == n { splitWatcher.watch(placed, display: display, learns: !evenly) }
        let unfitted = WindowService.unfittedIndices(goals: slots, landed: observed)
        let stuck = ordered.indices.filter { landed[$0] == nil || unfitted.contains($0) }
        let moved = n - stuck.count
        let split = SplitMemory.lookup(SplitKey(ordered, on: display), in: model.settings.learnedSplits)
        let kind: HelpEventKind = if moved < n {
            .tilePartial(moved: moved, total: n,
                         stuck: stuck.map { HelpEvent.appName(ordered[$0].window) })
        } else if evenly {
            .tiledEvenly(hasSplit: split != nil)
        } else {
            .tiled(usedSplit: learned)
        }
        // A split that restores its own order can land the windows in a different order from `ordered`.
        let after = onScreenOrder(placed, portrait: display.range.isPortrait)
        onEvent?(.make(kind: kind, source: source, display: display, group: after, split: split, previous: nil,
                       undoMarker: undoMarker))
        if alreadyThere, moved == n {
            return CommandResult(ok: true, message: "Already in your split · Tile Evenly for equal shares")
        }
        let message = (moved == n ? "Tiled \(n) window\(n == 1 ? "" : "s")" : "Tiled \(moved) of \(n) windows") + skippedNote
            + (learned ? " · your split" : evenly ? " evenly" : "")
            + (constrained > 0 ? " · \(constrained) kept \(constrained == 1 ? "its" : "their") own size" : "")
        return CommandResult(ok: moved > 0, message: message)
    }

    func undoLast(expectedMarker: Int? = nil) async throws(Failure) {
        if expectedMarker == nil {
            splitWatcher.undoSupersedesRecovery()
            splitWatcher.cancelPendingWork(includingLooks: false)
        }
        // Bracketed so the restore is never read as a hand adjustment; its end re-arms the watchers.
        splitWatcher.beginOwnMove()
        // Apps excluded since the move are left alone: no command moves an excluded app's windows.
        let result = await windows.undoLastWithFrames(excluding: Set(model.settings.excludedBundleIDs),
                                                      expectedMarker: expectedMarker)
        // Only the displays Undo touched: a pending look elsewhere (an app still opening) carries on.
        let touched = Set(result.frames.compactMap { frame in displays.displays.display(at: CGPoint(x: frame.midX, y: frame.midY))?.id.storageKey })
        if !touched.isEmpty {
            windows.mutationContext.supersedeLayouts(on: touched)
            if expectedMarker != nil {
                splitWatcher.explicitLayout(on: touched, ticket: windows.mutationContext.capture())
            }
        }
        splitWatcher.endOwnMove()
        switch result.outcome {
        case .restored: return
        case .nothing:
            throw Failure(message: expectedMarker == nil ? "Nothing to undo" : "The move described by the card is no longer available to undo")
        case let .refused(window): throw Failure(message: "Couldn’t restore \(HelpEvent.appName(window))")
        }
    }
}
