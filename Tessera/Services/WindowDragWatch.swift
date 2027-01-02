import AppKit
import os
import TesseraCore

/// Notices when the person drags or resizes another app's window, for Restore My Desk. It asks the window server twice
/// for each drag, at its start and its end, and never between them.
@MainActor
final class WindowDragWatch {
    typealias Windows = [(window: OpenWindow.Identity, frame: CGRect)]

    private final class MonitorTeardownBox: @unchecked Sendable {
        let monitors: [Any]
        init(_ monitors: [Any]) { self.monitors = monitors }
        @MainActor func removeAll() { monitors.forEach(NSEvent.removeMonitor) }
    }

    private let read: @Sendable () async -> Windows
    private let onMoved: (OpenWindow.Identity, CGRect) -> Void
    private let monitors = OSAllocatedUnfairLock<[Any]>(uncheckedState: [])
    /// Where the button went down, in the window server's coordinates, and the windows as the drag began.
    private var press: CGPoint?
    private var start: Task<Windows, Never>?
    private var pendingFinishes: [UUID: Task<Void, Never>] = [:]
    /// A resize begins a little outside the window, and the first read comes a little into the drag.
    private static let reach: CGFloat = 12

    init(read: @escaping @Sendable () async -> Windows, onMoved: @escaping (OpenWindow.Identity, CGRect) -> Void) {
        self.read = read
        self.onMoved = onMoved
    }

    deinit {
        let active = monitors.withLockUnchecked { list -> [Any] in
            defer { list = [] }
            return list
        }
        guard !active.isEmpty else { return }
        let box = MonitorTeardownBox(active)
        if Thread.isMainThread { MainActor.assumeIsolated { box.removeAll() } }
        else { Task { @MainActor in box.removeAll() } }
    }

    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            let previous = monitors.withLockUnchecked { list -> [Any] in
                defer { list = [] }
                return list
            }
            previous.forEach(NSEvent.removeMonitor)
            guard isOn else {
                cancelPendingFinishes()
                return cancel()
            }
            let add = { [weak self] (mask: NSEvent.EventTypeMask, act: @escaping @MainActor (WindowDragWatch, NSEvent) -> Void) in
                let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { event in
                    MainActor.assumeIsolated { if let self { act(self, event) } }
                }
                if let monitor { self?.monitors.withLockUnchecked { $0.append(monitor) } }
            }
            add(.leftMouseDown) { watch, event in
                watch.pressed(at: event.cgEvent?.location ?? CGEvent(source: nil)?.location ?? .zero)
            }
            add(.leftMouseDragged) { watch, _ in watch.dragged() }
            add(.leftMouseUp) { watch, _ in watch.released() }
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
        let token = UUID()
        pendingFinishes[token] = Task { [weak self, read, onMoved] in
            defer { self?.pendingFinishes[token] = nil }
            let before = await start.value
            // The app has the window's last frame a moment after the button comes up.
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard !Task.isCancelled else { return }
            let after = Dictionary(await read().map { ($0.window, $0.frame) }) { first, _ in first }
            guard !Task.isCancelled else { return }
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

    private func cancelPendingFinishes() {
        for task in pendingFinishes.values { task.cancel() }
        pendingFinishes = [:]
    }
}
