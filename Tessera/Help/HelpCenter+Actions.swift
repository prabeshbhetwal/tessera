import AppKit
import TesseraCore

/// A display and the visible windows on it, as `CommandExecutor.windowsOnDisplay` reads them.
private typealias DisplayWindows = (display: DisplayContext, found: [(window: WindowRef, frame: CGRect)])

/// The coach card's buttons. Anything that moves windows or changes a split first reads the event's display: when it no
/// longer holds the event's apps, or an Undo would no longer reverse what the card describes, the card says so and
/// nothing changes.
extension HelpCenter {
    func perform(_ action: CoachAction) {
        guard let tour else { return }
        switch action {
        case .next:
            guard tour.index + 1 < tour.steps.count else { return close() }
            var next = tour
            next.index += 1
            // From the light card this expands into the full coach: the seam a "try it" step points at is in the dim.
            next.presentation = dimmed(.full)
            show(next)
        case .done:
            close()
        case .skip:
            // Skip only appears on a "try it" step. The steps after it report what the drag did, so with no drag they
            // would be untrue (and their Undo would restore the wrong split): the tour ends.
            close()
        case .openSplitsSettings:
            close()
            presenter.showSettings(pane: .splits)
        case .tileEvenly, .tileAll, .undoMove, .forgetSplit, .undoSplitChange:
            let generation = self.generation
            let ticket = executor.windows.mutationContext.capture()
            Task {
                await WindowMutationScope.$ticket.withValue(ticket) {
                    await performChecked(action, tour: tour, generation: generation, ticket: ticket)
                }
            }
        }
    }

    private func performChecked(_ action: CoachAction, tour: Tour, generation: Int, ticket: WindowMutationContext.Ticket) async {
        guard generation == self.generation, !model.isReplacingSettings else { return }
        let current = await windows(for: action, event: tour.event, ticket: ticket)
        guard generation == self.generation, !model.isReplacingSettings else { return }
        guard let current else { return showChanged(tour) }
        await run(action, event: tour.event, current: current)
    }

    /// Whether the Undo on `event`'s card would work now, so the card offers it only then.
    func canUndoMove(_ event: HelpEvent) async -> Bool {
        guard event.undoMarker != nil else { return false }
        let ticket = executor.windows.mutationContext.capture()
        return await WindowMutationScope.$ticket.withValue(ticket) {
            await windows(for: .undoMove, event: event, ticket: ticket) != nil
        }
    }

    /// The windows on `event`'s display, or nil when they are no longer the ones the card describes or `action` would
    /// no longer do what it says.
    private func windows(for action: CoachAction, event: HelpEvent, ticket: WindowMutationContext.Ticket) async -> DisplayWindows? {
        if event.coversDisplays {
            guard action == .undoMove, executor.spacesStillShow(event), let display = event.cardDisplay(in: executor.displays.displays),
                  await executor.windows.canUndo(event.undoMarker) else { return nil }
            return (display, [])
        }
        let tiles = action == .tileEvenly || action == .tileAll || action == .undoSplitChange
        let current = try? await executor.windowsOnDisplayCounted(.id(event.displayKey),
            includeCovered: tiles && model.settings.tileIncludesCoveredWindows)
        let canUndo = action == .undoMove ? await executor.windows.canUndo(event.undoMarker) : false
        guard let current, current.skipped == 0,
              executor.windows.mutationContext.isCurrent(ticket, on: [event.displayKey], refreshSpaces: true),
              event.stillMatches(SplitKey(current.found, on: current.display),
                                 windows: HelpEvent.windowIdentities(current.found.map(\.window))),
              undoes(action, event: event, canUndo: canUndo) else { return nil }
        return (current.display, current.found)
    }

    /// An Undo reverses only what the card describes: the window history's latest step is still the event's own (a
    /// later move anywhere, or ‹ › to an older card, would otherwise undo something else), or the stored split is still
    /// the one the event left. Other actions need nothing more than the windows check. An event without a marker (its
    /// batch recorded no step of its own, see `WindowUndoHistory.merge`) is never undoable.
    private func undoes(_ action: CoachAction, event: HelpEvent, canUndo: Bool) -> Bool {
        switch action {
        case .undoMove:
            return canUndo
        case .forgetSplit, .undoSplitChange:
            guard let key = event.key else { return false }
            return SplitMemory.lookup(key, in: model.settings.learnedSplits) == event.split
        default:
            return true
        }
    }

    /// Runs a checked action. Commands go through `CommandBridge` as `.coach`: journalled, never coached. Called from
    /// a button's `Task`, never from `record`, so its settings writes don't land inside a reflow.
    private func run(_ action: CoachAction, event: HelpEvent, current: DisplayWindows) async {
        let display = DisplaySelector.id(event.displayKey)
        switch action {
        case .tileEvenly:
            await execute(.tileEvenly(display: display), event: event, action: action)
        case .tileAll:
            await execute(.tileWindows(display: display), event: event, action: action)
        case .undoMove:
            await execute(.undo, event: event, action: action)
        case .forgetSplit:
            forget(event, current: current)
        case .undoSplitChange:
            await execute(.tileWindows(display: display), event: event, action: action)
        case .next, .done, .skip, .openSplitsSettings:
            break
        }
    }

    /// Closes the card, then runs `command` as the menu bar does: the HUD shows its message, or why it failed.
    private func execute(_ command: Command, event: HelpEvent, action: CoachAction) async {
        close()
        let result = await CommandBridge.execute(command, source: .coach, coachRequest: .init(event: event, action: action))
        if result.ok {
            if let message = result.message { showHUD(message) }
        } else {
            showAlertHUD(result.message ?? "Command failed")
        }
    }

    /// Forgets the event's own split key, not whatever the display holds now, so ‹ › never forgets the wrong split.
    /// Then shows what that did, with an Undo that puts the split back.
    private func forget(_ event: HelpEvent, current: DisplayWindows) {
        guard let key = event.key, let tour else { return }
        let previous = SplitMemory.lookup(key, in: model.settings.learnedSplits)
        changeSplits(on: current.display.id.storageKey) { SplitMemory.forget(key, in: $0) }
        let forgotten = HelpEvent.make(
            kind: .splitForgotten, source: .coach, display: current.display,
            group: onScreenOrder(current.found, portrait: current.display.range.isPortrait), split: nil,
            previous: previous)
        journal.record(forgotten)
        show(Tour(event: forgotten, steps: [CoachScript.forgotten(forgotten, tileShortcut: tileAllShortcutLabel)],
                  presentation: tour.presentation, keyable: tour.keyable))
    }

    /// Discards the pending learn for the display whose remembered split is changing.
    private func changeSplits(on display: String, _ change: ([LearnedSplit]) -> [LearnedSplit]) {
        executor.splitWatcher.cancelLearning(on: display)
        model.settings.learnedSplits = change(model.settings.learnedSplits)
        executor.splitWatcher.armSoon()
    }

    /// The display no longer holds the event's apps: say so and offer only Done. Light, because the spotlight would
    /// outline where the windows used to be.
    private func showChanged(_ tour: Tour) {
        var changed = tour
        changed.steps[tour.index].body = CoachScript.changed
        changed.steps[tour.index].actions = [.done]
        changed.presentation = .light
        show(changed)
    }
}
