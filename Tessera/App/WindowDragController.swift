import AppKit
import TesseraCore

/// Swap and Drag to snap from the first movement to the drop: starts and stops the monitor with the settings, reads what
/// the dragged window may do, shows where it would go, and hands the drop to the command bridge.
@MainActor
final class WindowDragController {
    private struct Drag {
        let press: Int
        var plan: DragPlan?
        var displays: [DisplayContext]
        var others: [CGRect]
        var image: CGImage?
        var goal: WindowDragTracker.Goal?
        var lastAnnouncedLabel: String?
        var reading: Task<Void, Never>?
    }

    /// What this needs from the rest of the app. The native checks replace it.
    struct Hooks {
        /// Whether a drag may do anything now: no Ring, recorder or import in the way.
        var isAllowed: () -> Bool
        /// Shows a preview, or clears it.
        var draw: (PreviewLayers?, CGImage?, [DisplayContext]) -> Void
        /// The picture the preview style asks for, while the last argument stays true.
        var image: (WindowRef, @escaping @MainActor @Sendable () -> Bool) async -> CGImage?
        var run: (Command) -> Void
        var window: (DraggedWindow) async -> WindowRef?
        var source = WindowDragMonitor.Source()
    }

    private let executor: CommandExecutor
    private let hooks: Hooks
    private var monitor: WindowDragMonitor?
    /// Outputs of an earlier monitor can still be on their way.
    private var monitorID = 0
    private var drag: Drag?
    let cancellation = DragCancellation()
    private var lastSettings: (swaps: Bool, snap: DragSnapSettings)?

    init(executor: CommandExecutor, hooks: Hooks) {
        self.executor = executor
        self.hooks = hooks
        // Automatic moves wait for the hand until its drop has been claimed, not only until the button is up.
        let watchers = executor.splitWatcher, isButtonDown = watchers.mouseDown
        watchers.mouseDown = { [weak self] in isButtonDown() || self?.drag != nil }
        // A sleeping or locked Mac holds no drag.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancel() }
            }
        }
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        }
    }

    // The controller lives as long as the app, so its observers are never removed; they hold it weakly.

    var isListening: Bool { monitor != nil }
    /// A window is being dragged, and what it may do is known.
    var hasPlan: Bool { drag?.plan != nil }

    /// Listens while either feature is on and `isReady`. Off means off: no event tap and no thread.
    func update(isReady: Bool) {
        let settings = executor.model.settings
        if let lastSettings, lastSettings != (settings.dragSwapsWindows, settings.dragSnap) { cancel() }
        lastSettings = (settings.dragSwapsWindows, settings.dragSnap)
        guard isReady, settings.dragSwapsWindows || settings.dragSnap.enabled else { return stop() }
        guard monitor == nil else { return }
        monitorID += 1
        let id = monitorID
        let monitor = WindowDragMonitor(source: hooks.source, cancellation: cancellation) { [weak self] output, press in
            guard let self, self.monitorID == id, self.monitor != nil else { return }
            self.receive(output, press: press)
        }
        if monitor.start() { self.monitor = monitor }
    }

    private func stop() {
        monitor?.stop()
        monitor = nil
        finish()
    }

    /// Esc, the Ring, a locked screen, another Space or a change of displays. The window goes on following the hand.
    func cancel() {
        cancellation.bump()
        monitor?.cancel()
        executor.releaseDrop()
        finish()
    }

    /// For the native checks, which feed events to the monitor themselves.
    func deliver(_ type: CGEventType, _ event: CGEvent) { monitor?.deliver(type, event) }
    /// Safe to call from the keyboard tap's thread.
    var escape: @Sendable () -> Void {
        // The count first, on the keyboard's own thread: a release a moment later must already see it.
        { [cancellation, weak self] in
            cancellation.bump()
            Task { @MainActor in self?.cancel() }
        }
    }

    private func receive(_ output: WindowDragMonitor.Output, press: Int) {
        switch output {
        case let .began(window): began(window, press: press)
        case let .show(goal):
            guard drag?.press == press else { return }
            drag?.goal = goal
            draw()
        case let .drop(goal, point, cancellations):
            let plan = drag?.press == press ? drag?.plan : nil
            finish()
            guard let plan, hooks.isAllowed() else { return }
            let gate = DropGate { [cancellation] in cancellation.value != cancellations }
            let drop = WindowDrop(plan: plan, goal: goal, point: point, gate: gate)
            // From this moment the display is the drop's: the watcher must not act on the hand's move first.
            executor.holdForDrop(drop)
            hooks.run(.finishDrag(token: drop.token))
        case .ended:
            if drag?.press == press { finish() }
        }
    }

    private func began(_ window: DraggedWindow, press: Int) {
        finish()
        let displays = executor.displays.displays, ticket = executor.windows.mutationContext.capture()
        guard hooks.isAllowed(), executor.allowsDrag(of: NSRunningApplication(processIdentifier: window.pid)?.bundleIdentifier),
              !displays.isEmpty, displays.allSatisfy(ticket.topology.contains) else { monitor?.prepare(nil, press: press); return }
        drag = Drag(press: press, displays: displays, others: window.others.map(\.frame))
        drag?.reading = Task { [weak self, hooks, executor] in
            let readSystem = SystemTiling.current
            async let system = Task.detached { readSystem() }.value
            guard let ref = await hooks.window(window), !Task.isCancelled, executor.allowsDrag(of: ref.bundleID) else {
                self?.leaveAlone(press)
                return
            }
            let plan = await executor.planDrag(of: ref, dragged: window, ticket: ticket), tiling = await system
            guard let self, !Task.isCancelled, drag?.press == press else { return }
            drag?.plan = plan
            monitor?.prepare(.init(displays: displays, snap: executor.model.settings.dragSnap, system: tiling, board: plan.board), press: press)
            let image = await hooks.image(ref) { [weak self] in self?.drag?.press == press }
            guard !Task.isCancelled, drag?.press == press, image != nil else { return }
            drag?.image = image
            draw()
        }
    }

    private func leaveAlone(_ press: Int) {
        guard drag?.press == press else { return }
        monitor?.prepare(nil, press: press)
        finish()
    }

    private func finish() {
        guard let drag else { return }
        drag.reading?.cancel()
        self.drag = nil
        hooks.draw(nil, nil, drag.displays)
    }

    private func draw() {
        guard let drag, let plan = drag.plan else { return }
        let layers: PreviewLayers? = drag.goal.flatMap { goal in self.layers(for: goal, plan: plan, in: drag) }
        hooks.draw(layers, layers == nil ? nil : drag.image, drag.displays)
        guard let label = layers?.label else {
            self.drag?.lastAnnouncedLabel = nil
            return
        }
        guard label != drag.lastAnnouncedLabel else { return }
        self.drag?.lastAnnouncedLabel = label
        guard executor.model.settings.announceSelection, NSWorkspace.shared.isVoiceOverEnabled else { return }
        VoiceOverAnnouncement.post(label)
    }

    /// The Ring's preview: the destination, and outlines of where the other windows go.
    private func layers(for goal: WindowDragTracker.Goal, plan: DragPlan, in drag: Drag) -> PreviewLayers? {
        let target: CGRect, others: [CGRect], action: WindowAction, name: String?
        switch goal {
        case let .snap(edge):
            guard let place = executor.edgeSnapGoal(edge, for: plan) else { return nil }
            (target, action, name) = (place.frame, edge.action, nil)
            others = plan.surroundings.neighbourGoals(for: place.frame, displays: drag.displays)
        case let .swap(slot):
            guard let board = plan.board, plan.members.indices.contains(slot) else { return nil }
            (target, action) = (board.slots[slot], .center)
            name = "Swap with \(HelpEvent.appName(plan.members[slot].window))"
            others = [board.slots[0]]
        }
        return PreviewModel.layers(
            PreviewInput(target: target, current: nil, neighbours: drag.others, neighbourGoals: others,
                         selection: .wedge(index: 0, action: action), reduceMotion: OverlayAccessibility.shared.reduceMotion, name: name),
            settings: executor.model.settings.preview)
    }
}
