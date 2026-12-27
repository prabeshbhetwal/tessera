import AppKit
import Observation

/// One stage-grip drag from first touch to release. Every way a drag can stop (release, Esc, SwiftUI resetting
/// or cancelling the gesture, the grip disappearing, Tessera losing focus) releases the Esc monitor, the stage's
/// hold and the deferred save exactly once. After Esc or losing focus, the rest of that gesture is ignored rather
/// than starting a new drag.
@MainActor
@Observable
final class StageGripDrag {
    struct Actions {
        var begin: () -> Void
        var change: (CGFloat) -> Void
        var cancel: () -> Void
        var end: () -> Void
        /// Holds the stage still and, for a grip that edits settings, defers saving until the drag ends.
        var hold: (Bool) -> Void
    }

    enum Phase { case idle, dragging, spent }

    private(set) var phase = Phase.idle
    @ObservationIgnored private var actions: Actions?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    var isDragging: Bool { phase == .dragging }

    /// The gesture moved. Starts a drag on the first move of a gesture, then reports each move.
    func changed(_ dx: CGFloat, actions: Actions) {
        switch phase {
        case .idle: start(actions); actions.change(dx)
        case .dragging: self.actions?.change(dx)
        case .spent: break
        }
    }

    /// Esc: puts back what the drag started with and stops listening to the rest of the gesture.
    func escape() {
        guard phase == .dragging else { return }
        actions?.cancel()
        release(next: .spent)
    }

    /// Tessera lost focus mid-drag: keep the value reached and stop listening to the rest of the gesture.
    func resign() {
        guard phase == .dragging else { return }
        release(next: .spent)
    }

    /// The gesture ended, was reset or cancelled, or the grip went away. Ready for the next gesture.
    func ended() {
        if phase == .dragging { release(next: .idle) } else { phase = .idle }
    }

    private func start(_ actions: Actions) {
        self.actions = actions
        phase = .dragging
        actions.hold(true)
        actions.begin()
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return event }
            // Local monitors run on the main thread.
            MainActor.assumeIsolated { self?.escape() }
            return nil
        }) { monitors.append(monitor) }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resign() }
        })
    }

    private func release(next: Phase) {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        phase = next
        let actions = actions
        self.actions = nil
        actions?.end()
        actions?.hold(false)
    }
}
