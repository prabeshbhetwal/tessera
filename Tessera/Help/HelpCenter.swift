import AppKit
import TesseraCore

/// Owns the coach. Keeps the last few help events in a journal, asks `CoachPolicy` whether a card appears on its own,
/// opens the latest event on request (⌃⌥/, the menu bar, `tessera explain`) and runs the card's buttons
/// (`HelpCenter+Actions`).
///
/// Events can arrive from inside Tessera's own moves (the split watcher's reflow), so recording one only ever puts a
/// card on screen. Every window move or split change runs later, in a `Task`.
@MainActor
final class HelpCenter {
    /// The event on the card, its steps, and which step is showing.
    struct Tour {
        var event: HelpEvent
        var steps: [CoachStep]
        var index = 0
        var presentation: CoachPresentation
        var keyable: Bool

        var step: CoachStep { steps[index] }
    }

    let model: SettingsModel
    let executor: CommandExecutor
    let presenter: WindowPresenter
    let showHUD: (String) -> Void
    let showAlertHUD: (String) -> Void
    private let displays: DisplayService
    private let isRingOpen: () -> Bool
    private let coach = CoachController()
    /// Also written by a forget from the card (`HelpCenter+Actions`), so ⌃⌥/ and ‹ › can explain it later.
    var journal = HelpJournal()
    private var policy = CoachPolicy()
    /// The tips on the card now, remembered as seen once it closes.
    private var receipt = TipReceipt()
    /// Seen moments queued for the deferred `model.settings.help` write, so the same turn never re-triggers them.
    private var pendingSeenMoments: Set<String> = []
    private var interruptions: HelpInterruptions?
    private(set) var tour: Tour?
    /// Bumped by every show and close, so an action that awaited the display's windows never acts on a newer card.
    private(set) var generation = 0

    init(model: SettingsModel, displays: DisplayService, executor: CommandExecutor, presenter: WindowPresenter,
         showHUD: @escaping (String) -> Void, showAlertHUD: ((String) -> Void)? = nil, isRingOpen: @escaping () -> Bool) {
        self.model = model
        self.displays = displays
        self.executor = executor
        self.presenter = presenter
        self.showHUD = showHUD
        self.showAlertHUD = showAlertHUD ?? showHUD
        self.isRingOpen = isRingOpen
        coach.onAction = { [weak self] in self?.perform($0) }
        coach.onClose = { [weak self] in self?.close() }
        coach.onBrowse = { [weak self] in self?.browse($0) }
        coach.onDontShow = { [weak self] in
            self?.updateHelp { $0.autoShow = false }
            self?.close()
        }
        interruptions = HelpInterruptions { [weak self] in self?.interrupt() }
    }

    /// Journals `event` and shows the coach when `CoachPolicy` says so. A learn for the windows a "try it" step waits
    /// on moves that tour on instead.
    func record(_ event: HelpEvent) {
        if let tour, tour.step.waitsForLearn, case .splitLearned = event.kind,
           tour.event.stillMatches(event.key, windows: event.windows),
           tour.index + 1 < tour.steps.count {
            var next = tour
            // Where the windows ended up, and the split the learn replaced: the next step's Undo restores it.
            next.event.apps = event.apps
            next.event.frames = event.frames
            next.event.split = event.split
            next.event.previousSplit = event.previousSplit
            next.index += 1
            journal.record(event)
            // The tour just explained this learn and the neighbours following; neither shows again on its own.
            if !tour.keyable { receipt.shown([.splitLearned, .neighboursFollowed]) }
            show(next)
            return
        }
        journal.record(event)
        dropStaleUndo()
        guard display(for: event) != nil else { return }
        let context = CoachContext(
            ringOpen: isRingOpen(), mouseDown: NSEvent.pressedMouseButtons != 0,
            secondsSinceTyping: CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown),
            coachShowing: coach.isShowing, now: Date())
        let previousTile = event.key.flatMap { journal.lastTile(for: $0, before: event.id) }
        var effectiveHelp = model.settings.help
        effectiveHelp.seenMoments.formUnion(pendingSeenMoments)
        guard let presentation = policy.presentation(for: event, help: effectiveHelp,
                                                      previousTile: previousTile, context: context) else { return }
        show(Tour(event: event, steps: steps(for: event), presentation: dimmed(presentation), keyable: false))
        if tour != nil, let moment = event.moment { receipt.shown([moment]) }
    }

    /// What Just Happened?: the latest event, opened on request.
    func explainLatest() {
        guard let event = journal.latest else {
            showAlertHUD("Nothing to explain yet")
            return
        }
        open(event)
    }

    // MARK: Showing

    /// `event` from its first step, on request: the card takes the keyboard and ‹ › browse the journal.
    private func open(_ event: HelpEvent) {
        guard display(for: event) != nil else {
            showAlertHUD("That display isn\u{2019}t connected.")
            return
        }
        rememberSeen()
        guard event.undoMarker != nil else { return show(requested(event, canUndoMove: false)) }
        generation += 1
        let shown = generation
        Task {
            let canUndoMove = await canUndoMove(event)
            if shown == generation { show(requested(event, canUndoMove: canUndoMove)) }
        }
    }

    private func requested(_ event: HelpEvent, canUndoMove: Bool) -> Tour {
        // Undo has no windows to spotlight, so a dim would only darken the screen.
        Tour(event: event, steps: steps(for: event, canUndoMove: canUndoMove),
             presentation: event.frames.isEmpty ? .light : dimmed(.full), keyable: true)
    }

    /// Something newer has happened, so the Undo on an open card may have nothing left to take back.
    private func dropStaleUndo() {
        guard let tour, tour.steps.contains(where: { $0.actions.contains(.undoMove) }) else { return }
        let shown = generation
        Task {
            guard await !canUndoMove(tour.event), shown == generation else { return }
            var current = tour
            current.steps = steps(for: tour.event, canUndoMove: false)
            show(current)
        }
    }

    private func browse(_ delta: Int) {
        guard let id = tour?.event.id,
              let event = delta < 0 ? journal.event(before: id) : journal.event(after: id) else { return }
        open(event)
    }

    /// `.light` when Settings › Motion & Feedback › Tips › Dim the screen behind tips is off.
    /// The drag tour needs both learning and neighbour resizing; without either the drag could never finish it.
    private func steps(for event: HelpEvent, canUndoMove: Bool = true) -> [CoachStep] {
        let s = model.settings
        return CoachScript.steps(for: event, dragTour: s.learnSplits && s.splitReflowsNeighbours, canUndoMove: canUndoMove,
                                 tileShortcut: tileAllShortcutLabel)
    }

    /// The live configured shortcut for Tile All Windows when enabled and bound; nil when paused or unbound.
    var tileAllShortcutLabel: String? {
        let s = model.settings
        guard s.hotkeysEnabled else { return nil }
        return s.hotkeys.first {
            guard $0.enabled, !$0.hotkey.isNone else { return false }
            if case .tileWindows = $0.command { return true }
            return false
        }?.hotkey.displayString
    }

    func dimmed(_ presentation: CoachPresentation) -> CoachPresentation {
        model.settings.help.dimScreen ? presentation : .light
    }

    /// Puts the tour's current step on its event's display. When that display has gone, the card closes instead.
    func show(_ tour: Tour) {
        guard let display = display(for: tour.event) else {
            interrupt()
            return
        }
        self.tour = tour
        interruptions?.displayFrame = display.frame
        generation += 1
        var presentation = tour.presentation
        var theme = model.settings.activeTheme
        // With the dim off, a "try it" step still needs its pulsing seam: a clear dim draws only that.
        if tour.step.spotlight == .seam, !model.settings.help.dimScreen {
            presentation = .full
            theme.preview.dimStrength = 0
        }
        let canBrowseEarlier = journal.event(before: tour.event.id) != nil
        let canBrowseLater = journal.event(after: tour.event.id) != nil
        let showsJournalControls = journal.events.count > 1
        coach.present(step: tour.step, index: tour.index, count: tour.steps.count, event: tour.event,
                      display: display, presentation: presentation, keyable: tour.keyable, theme: theme,
                      appearance: model.settings.appearance,
                      canBrowseEarlier: canBrowseEarlier, canBrowseLater: canBrowseLater,
                      showsJournalControls: showsJournalControls, showsDontShow: model.settings.help.autoShow)
    }

    func close() {
        rememberSeen()
        endTour()
        coach.dismiss()
    }

    /// The Space, display, session or permission the card relied on has gone: it leaves at once, no other app is
    /// brought forward, and a tip that was still up can show again.
    func interrupt() {
        receipt.interrupted()
        endTour()
        coach.dismiss(takenAway: true)
    }

    private func endTour() {
        tour = nil
        interruptions?.displayFrame = nil
        generation += 1
    }

    private func rememberSeen() {
        let moments = receipt.closed()
        guard !moments.isEmpty else { return }
        pendingSeenMoments.formUnion(moments)
        updateHelp { [weak self] help in
            help.seenMoments.formUnion(moments)
            self?.pendingSeenMoments.subtract(moments)
        }
    }

    /// Settings writes run `Coordinator.settingsChanged` at once. `record` can be called in the middle of a watcher's
    /// reflow, so every write from here waits for the next turn of the main actor.
    func updateHelp(_ change: @escaping @MainActor (inout HelpSettings) -> Void) {
        Task { @MainActor [model] in change(&model.settings.help) }
    }

    private func display(for event: HelpEvent) -> DisplayContext? {
        event.cardDisplay(in: displays.displays)
    }
}
