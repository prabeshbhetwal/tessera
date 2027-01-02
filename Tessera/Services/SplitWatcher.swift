import AppKit
import ApplicationServices
import os
import TesseraCore

/// Watches one display's tiled windows (see `SplitWatchers`) for hand adjustments. About a second after the person stops
/// moving or resizing them, it re-reads the display; when one window changed, the windows beside it follow its new
/// edges (`splitReflowsNeighbours`), and the arrangement is then remembered as a learned split. Tessera's own moves are
/// ignored (see `beginOwnMove`); they never end the watch.
///
/// Observers hold a weak refcon box (`AXWeakBox`) and `deinit` tears down any remaining run-loop sources so callbacks
/// can never UAF even if a watcher is dropped without `stop()`.
@MainActor
final class SplitWatcher {
    /// Quiet time after the last move or resize before the arrangement is learned.
    static let debounce: Duration = .seconds(1)
    /// How long a Tessera move's own notifications keep arriving after the move returns.
    static let settle: Duration = .milliseconds(300)

    var onLearned: ((String) -> Void)?
    var onHelpEvent: ((HelpEvent) -> Void)?
    /// The watched group changed (a window joined or left) and the watch ended; `SplitWatchers` re-arms.
    var onEnded: (() -> Void)?
    var onReflowBegan: (() -> Void)?
    var onReflowEnded: (() -> Void)?
    var onReflowMoved: ((ManagedWindowGroup) -> Void)?
    var onHandBegan: (() -> Void)?
    var onManualDeparture: (() -> Void)?
    var reservedFrames: () -> [CGRect] = { [] }
    var soloOnly = false
    /// A watched window closed or was minimised (see `closed`): the group as it last settled, its display's storage
    /// key, and whether a minimise rather than a close ended the watch.
    var onWindowClosed: ((_ group: [(window: WindowRef, frame: CGRect)], _ displayKey: String, _ minimised: Bool, _ baselineAt: ContinuousClock.Instant) -> Void)?
    /// Watched windows minimised under `splitOnMinimise == .leaveSpace`: reserve their slots before ending the watch.
    var onReserveMinimised: (@MainActor (_ windows: [WindowRef], _ displayKey: String) async -> Void)?

    private static let notifications = [kAXMovedNotification, kAXResizedNotification, kAXUIElementDestroyedNotification,
                                        kAXWindowMiniaturizedNotification]

    let windows: WindowService
    let displays: DisplayService
    let model: SettingsModel
    let mouseButtonsPressed: () -> Bool
    private let observations = OSAllocatedUnfairLock(initialState: [AXWindowObservation]())
    private(set) var key: SplitKey?
    /// The windows themselves: another Space can hold the same apps (the same `key`) in different windows.
    private(set) var watched: [WindowRef] = []
    /// False for Tile Evenly: neighbours still follow a hand adjustment, but the arrangement is never saved.
    var learns = true
    /// Tessera moves in flight, and when the notifications of the last one to end stop counting as Tessera's.
    private var ownMoves = 0
    private var ignoreUntil: ContinuousClock.Instant = .now
    var pending: Task<Void, Never>?
    private var scheduled = 0
    /// An adjustment is waiting out its debounce, or being followed and learned.
    var hasPendingAdjustment: Bool { pending != nil }
    var baselineTask: Task<Void, Never>?
    var baselineTaskID: UUID?
    /// Bumped by every `stop()` and `cancelAdjustment()`, so a debounce or learn begun earlier never writes.
    var generation = 0
    /// Bumped only by `stop()`, so adjustment cancellations never abort an in-flight leave-space reservation.
    private var watchGeneration = 0
    private var pendingMinimised: [WindowRef] = []
    private var minimiseReservationTask: Task<Void, Never>?
    private var minimiseReservationID: UUID?
    var isReservingMinimised: Bool { minimiseReservationTask != nil || !pendingMinimised.isEmpty }
    var watchContext: WindowMutationContext.Ticket?
    var revision: Int { generation }
    var settledGroup: (group: ManagedWindowGroup, at: ContinuousClock.Instant) { (baseline, baselineAt) }
    /// The group as it last settled, to tell which window the person changed (see `reflow`).
    var baseline: [(window: WindowRef, frame: CGRect)] = [] {
        didSet { baselineAt = .now }
    }
    private var baselineAt: ContinuousClock.Instant = .now
    /// A hand adjustment is waiting for its debounce; a baseline read now would absorb it.
    var adjusting = false
    /// The watched window that reported the adjustment while a mouse button was down.
    var handWindow: WindowRef?
    /// Kept while the neighbours follow and settle.
    var resizedByHand: WindowRef?
    /// Recent reflows that followed an app's own change, limited so one bouncing its own size can't go on for ever.
    var autoReflows: [ContinuousClock.Instant] = []
    /// A neighbour refused the last reflow, and is being asked once more.
    var refusedReflows = 0
    /// Looks in a row that an app left unanswered (`GroupRead.unanswered`).
    var unansweredLooks = 0
    static let unansweredLimit = 5

    init(windows: WindowService, displays: DisplayService, model: SettingsModel,
         mouseButtonsPressed: @escaping () -> Bool = { NSEvent.pressedMouseButtons != 0 }) {
        self.windows = windows
        self.displays = displays
        self.model = model
        self.mouseButtonsPressed = mouseButtonsPressed
    }

    deinit { observations.withLock { $0 }.forEach { $0.stop() } }

    /// Starts watching `group`, the windows on `display`. Replaces any earlier watch.
    func watch(_ group: [(window: WindowRef, frame: CGRect)], display: DisplayContext, learns: Bool = true) {
        stop()
        guard model.settings.learnSplits else { return }
        key = SplitKey(group, on: display)
        self.learns = learns
        watched = group.map(\.window)
        watchContext = WindowMutationScope.ticket ?? windows.mutationContext.capture()

        let generation = watchGeneration
        let registrations = Dictionary(grouping: watched, by: \.pid).map { pid, refs in
            AXWindowObservation(pid: pid, windows: refs, notifications: Self.notifications) { [weak self] name, element in
                guard let self, self.watchGeneration == generation else { return }
                self.handle(name, element: element)
            }
        }
        observations.withLock { $0 = registrations }
        baseline = group  // the frames now, so a window closed before the refresh below lands leaves its tiled gap to fill
        refreshBaseline()  // the frames Tile just set
    }

    /// Re-reads the group once Tessera's moves have settled, so the next hand adjustment is compared with where the
    /// windows are now. Skipped while a hand adjustment waits to be learned: that pass compares with the old baseline.
    func refreshBaseline() {
        baselineTask?.cancel()
        baselineTask = nil
        baselineTaskID = nil
        guard key != nil, !isReservingMinimised else { return }
        let generation = self.generation
        let token = UUID()
        baselineTaskID = token
        baselineTask = Task { [weak self] in
            defer {
                if self?.baselineTaskID == token {
                    self?.baselineTask = nil
                    self?.baselineTaskID = nil
                }
            }
            repeat {
                do { try await Task.sleep(for: Self.settle) } catch { return }
            } while self?.quiet == false
            guard let self, !Task.isCancelled, generation == self.generation, !self.adjusting else { return }
            let group = await self.currentGroup().found
            guard !Task.isCancelled, generation == self.generation, !self.adjusting, self.quiet, let group else { return }
            self.baseline = group.visible
        }
    }

    /// Stops watching: removes every notification and run-loop source and drops any pending learn.
    func stop() {
        watchGeneration += 1
        minimiseReservationTask?.cancel()
        minimiseReservationTask = nil
        minimiseReservationID = nil
        pendingMinimised = []
        cancelAdjustment()
        let registrations = observations.withLock { values in
            defer { values.removeAll() }
            return values
        }
        registrations.forEach { $0.stop() }
        key = nil
        watchContext = nil
        watched = []
        baseline = []
    }

    /// Brackets each of Tessera's own moves (`CommandExecutor.place`; balance every begin with an end). Moves and
    /// resizes while any is in flight, and for `settle` after the last one ends, are Tessera's and are ignored; the
    /// baseline is then re-read, so a command's move never counts as the person's.
    func beginOwnMove() {
        ownMoves += 1
    }

    func endOwnMove() {
        assert(ownMoves > 0, "unbalanced SplitWatcher.endOwnMove()")
        ownMoves = max(0, ownMoves - 1)
        guard ownMoves == 0 else { return }
        ignoreUntil = .now + Self.settle
        refreshBaseline()
    }

    func handle(_ notification: String, element: AXUIElement) {
        // A queued callback from an earlier group must not close or adjust its replacement.
        guard key != nil, let window = watched.first(where: { CFEqual($0.element, element) }) else { return }
        if soloOnly {
            switch notification {
            case kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification:
                stop()
                onEnded?()
                return
            default:
                guard mouseButtonsPressed() || handWindow != nil else { return }
            }
        }
        switch notification {
        case kAXUIElementDestroyedNotification:
            closed()
        case kAXWindowMiniaturizedNotification:
            if model.settings.minimiseFillsGap {
                closed(minimised: true)
            } else if let display = key?.display, onReserveMinimised != nil {
                enqueueMinimisedReservation(window, display: display)
            }
        default:
            guard !isReservingMinimised else { return }
            if quiet {
                adjusting = true
                if mouseButtonsPressed(), handWindow == nil {
                    handWindow = window
                    onHandBegan?()
                }
                schedule()
            }
        }
    }

    /// Accumulates consecutive minimisations under Leave Space and commits the full set before stopping the watch,
    /// keeping reservation work separate from the adjustment debounce task (`pending`).
    private func enqueueMinimisedReservation(_ window: WindowRef, display: String) {
        guard !pendingMinimised.contains(window) else { return }
        pendingMinimised.append(window)
        cancelAdjustment()
        guard minimiseReservationTask == nil else { return }
        let ticket = watchContext
        let watchGen = watchGeneration
        let token = UUID()
        minimiseReservationID = token
        minimiseReservationTask = Task { [weak self] in
            await WindowMutationScope.$ticket.withValue(ticket) {
                guard let self else { return }
                defer {
                    if self.minimiseReservationID == token {
                        self.minimiseReservationTask = nil
                        self.minimiseReservationID = nil
                    }
                }
                while !Task.isCancelled, self.watchGeneration == watchGen, !self.pendingMinimised.isEmpty {
                    let batch = self.pendingMinimised
                    self.pendingMinimised.removeAll()
                    await self.onReserveMinimised?(batch, display)
                }
                guard !Task.isCancelled, self.watchGeneration == watchGen else { return }
                // Keep the old observers alive until the next read has accounted for every missing member.
                // Another minimise can arrive after this reservation finishes and before re-arm runs.
                self.onEnded?()
            }
        }
    }

    /// A watched window closed or was `minimised`, or its app quit: the watch ends, and `onWindowClosed` gets the group
    /// as it last settled.
    func closed(minimised: Bool = false) {
        if minimised, !model.settings.minimiseFillsGap {
            stop()
            onEnded?()
            return
        }
        guard let display = key?.display else { return }
        let group = baseline
        let observedAt = baselineAt
        stop()
        onWindowClosed?(group, display, minimised, observedAt)
    }

    /// A hand adjustment waits to be handled, a leave-space reservation is committing, or a move (Tessera's or this
    /// watcher's reflow) is settling: re-arming now would drop it.
    var isBusy: Bool { adjusting || !quiet || isReservingMinimised }

    /// No Tessera move is in flight or still settling.
    private var quiet: Bool { ownMoves == 0 && ContinuousClock.now >= ignoreUntil }

    /// (Re)starts the debounce; the learn runs when it ends.
    private func schedule() {
        pending?.cancel()
        let generation = self.generation
        let ticket = watchContext
        scheduled += 1
        let mine = scheduled
        pending = Task { [weak self] in
            await WindowMutationScope.$ticket.withValue(ticket) {
                do { try await Task.sleep(for: Self.debounce) } catch { return }
                await self?.learnNow(generation)
                // Unless that pass asked for another look.
                if let self, self.scheduled == mine { self.pending = nil }
            }
        }
    }

    /// An app that didn't answer is no sign that the group was taken apart. Looks a few more times, then lets this
    /// adjustment go but keeps the watch and the baseline, so the next one is still measured from the same arrangement.
    private func lookAgain() {
        unansweredLooks += 1
        guard unansweredLooks >= Self.unansweredLimit else {
            adjusting = true
            schedule()
            return
        }
        unansweredLooks = 0
        handWindow = nil
        resizedByHand = nil
    }

    private func learnNow(_ generation: Int) async {
        guard generation == self.generation, let key else { return }
        guard model.settings.learnSplits else {
            stop()
            return
        }
        // Wait for Tessera's moves and the person's drag to settle before measuring.
        guard quiet, handWindow == nil || !mouseButtonsPressed() else {
            schedule()
            return
        }
        if soloOnly {
            await learnSolo(generation, key: key)
            return
        }
        adjusting = false  // this pass handles it
        let read = await currentGroup()
        // A newer move (which cancels this task), a stop or a new watch while reading: the newer state wins.
        guard generation == self.generation, !Task.isCancelled else { return }
        guard quiet else {
            adjusting = true
            schedule()
            return
        }
        // The display is gone, or a window joined, left or moved to another display: this is no longer the
        // arrangement that was tiled.
        guard let group = read.found else {
            var removed: [Bool] = []
            var protectedMinimised: [WindowRef] = []
            for window in watched {
                if let kind = await windows.removalKind(of: window) {
                    if kind, !model.settings.minimiseFillsGap { protectedMinimised.append(window) }
                    else { removed.append(kind) }
                }
            }
            guard generation == self.generation, !Task.isCancelled else { return }
            if !protectedMinimised.isEmpty {
                await onReserveMinimised?(protectedMinimised, key.display)
                guard generation == self.generation, !Task.isCancelled else { return }
            }
            if !removed.isEmpty { closed(minimised: removed.allSatisfy { $0 }) }
            else if !protectedMinimised.isEmpty { onEnded?() }
            else if case .unanswered = read { lookAgain() }
            else {
                if handWindow != nil, let ticket = watchContext,
                   windows.mutationContext.isCurrent(ticket, on: [key.display], refreshSpaces: true) {
                    onManualDeparture?()
                    stop()
                }
                onEnded?()
            }
            return
        }
        unansweredLooks = 0
        var (display, visible) = group
        if learns, let handWindow,
           let before = baseline.first(where: { $0.window == handWindow })?.frame,
           let after = visible.first(where: { $0.window == handWindow })?.frame,
           abs(before.width - after.width) > 1 || abs(before.height - after.height) > 1 {
            resizedByHand = handWindow
        }
        let reflowed = await reflow(visible, display: display)
        guard generation == self.generation, !Task.isCancelled else { return }
        if let reflowed {
            guard reflowed.verified else { adjusting = true; schedule(); return }
            let landed = await currentGroup().found
            guard generation == self.generation, !Task.isCancelled else { return }
            // The resized window was not part of the move. It may have changed again while its neighbours glided.
            guard !mouseButtonsPressed(), let landed, landed.visible.count == reflowed.frames.count,
                  landed.visible.allSatisfy({ entry in
                      reflowed.frames.contains { $0.window == entry.window && CommandExecutor.sameFrame($0.frame, entry.frame) }
                  }) else { adjusting = true; schedule(); return }
            visible = landed.visible
        }
        baseline = visible
        let handMade = handWindow != nil
        let resized = resizedByHand
        handWindow = nil
        resizedByHand = nil
        guard learns, handMade, visible.count > 1 else { return }
        let previous = SplitMemory.lookup(key, in: model.settings.learnedSplits)
        switch save(visible, display: display, onlyIfChanged: true, resizedByHand: resized) {
        case .failure(let rejection):
            onHelpEvent?(.make(kind: .splitNotLearned(reason: rejection.message), source: .hand, display: display,
                               group: onScreenOrder(visible, portrait: display.range.isPortrait),
                               split: nil, previous: nil))
        case .success((_, false)):
            return
        case .success((_, true)):
            let split = SplitMemory.lookup(key, in: model.settings.learnedSplits)
            onLearned?("Learned split · \(SplitLabel.apps(key)) · \(SplitLabel.display(key, displays: [display]))")
            onHelpEvent?(.make(kind: .splitLearned, source: .hand, display: display,
                               group: onScreenOrder(visible, portrait: display.range.isPortrait), split: split,
                               previous: previous))
        }
    }
}
