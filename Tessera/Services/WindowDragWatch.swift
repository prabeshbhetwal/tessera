import AppKit
import TesseraCore

/// Notices when the person drags or resizes another app's window, for Restore My Desk. It asks the window server twice
/// for each drag, at its start and its end, and never between them.
@MainActor
final class WindowDragWatch {
    typealias Windows = [(window: OpenWindow.Identity, frame: CGRect)]

    private let read: @Sendable () async -> Windows
    private let onMoved: (OpenWindow.Identity, CGRect) -> Void
    private var monitors: [Any] = []
    /// Where the button went down, in the window server's coordinates, and the windows as the drag began.
    private var press: CGPoint?
    private var start: Task<Windows, Never>?
    /// A resize begins a little outside the window, and the first read comes a little into the drag.
    private static let reach: CGFloat = 12

    init(read: @escaping @Sendable () async -> Windows, onMoved: @escaping (OpenWindow.Identity, CGRect) -> Void) {
        self.read = read
        self.onMoved = onMoved
    }

    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []
            guard isOn else { return cancel() }
            let add = { [weak self] (mask: NSEvent.EventTypeMask, act: @escaping @MainActor (WindowDragWatch) -> Void) in
                let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { _ in
                    MainActor.assumeIsolated { if let self { act(self) } }
                }
                if let monitor { self?.monitors.append(monitor) }
            }
            add(.leftMouseDown) { $0.pressed(at: CGEvent(source: nil)?.location ?? .zero) }
            add(.leftMouseDragged) { $0.dragged() }
            add(.leftMouseUp) { $0.released() }
        }
    }

    func pressed(at point: CGPoint) {
        press = point
        start = nil
    }

    func dragged() {
        guard press != nil, start == nil else { return }
        start = Task { [read] in await read() }
    }

    func released() {
        guard let press, let start else { return cancel() }
        cancel()
        Task { [read, onMoved] in
            let before = await start.value
            // The app has the window's last frame a moment after the button comes up.
            try? await Task.sleep(for: .milliseconds(150))
            let after = Dictionary(await read().map { ($0.window, $0.frame) }) { first, _ in first }
            let moved = before.first { entry in
                guard entry.frame.insetBy(dx: -Self.reach, dy: -Self.reach).contains(press),
                      let now = after[entry.window] else { return false }
                return !WindowPlace.matches(entry.frame, now)
            }
            if let moved, let now = after[moved.window] { onMoved(moved.window, now) }
        }
    }

    private func cancel() {
        press = nil
        start = nil
    }
}
