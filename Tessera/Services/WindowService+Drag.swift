import AppKit
import ApplicationServices
import TesseraCore

/// Reads for a window being dragged by hand.
extension WindowService {
    /// The window a drag moves, asked for once per drag and off the main thread. Nil for one Tessera leaves alone (a
    /// sheet, a dialog, a panel, a full-screen window) and when its app doesn't answer within `timeout`.
    nonisolated func window(for dragged: DraggedWindow) async -> WindowRef? {
        await Self.previewRead(on: PreviewReadLane.queue(for: dragged.pid)) {
            let app = AXUIElementCreateApplication(dragged.pid)
            AXUIElementSetMessagingTimeout(app, Self.timeout)
            guard let element = (AX.value(app, kAXWindowsAttribute) as? [AXUIElement])?.first(where: {
                AXUIElementSetMessagingTimeout($0, Self.timeout)
                return SPI.windowID(of: $0) == dragged.id
            }), case .standard = WindowInspection.reading(AX.windowSnapshot(element), stillExists: { false }) else { return nil }
            return WindowRef(element: element, pid: dragged.pid, windowID: dragged.id,
                             bundleID: NSRunningApplication(processIdentifier: dragged.pid)?.bundleIdentifier)
        }
    }

    enum Cover { case clear, covered, gone }

    /// What is over `target` at `point`, besides the `dragged` window and what macOS draws itself. `gone` when it is no
    /// longer there itself, or nobody can say. Asks the window server only.
    nonisolated func cover(of target: WindowRef, at point: CGPoint, ignoring dragged: WindowRef, primaryHeight: CGFloat) async -> Cover {
        await Self.previewRead(on: PreviewReadLane.queue(for: 0)) { [windowRows] in
            let there = WindowInSight.list(windowRows(), primaryHeight: primaryHeight, withCovers: true)
                .filter { $0.id != dragged.windowID && $0.frame.contains(point) }
            guard there.contains(where: { $0.id == target.windowID }) else { return .gone }
            return there.first?.id == target.windowID ? .clear : .covered
        } ?? .gone
    }

    /// Where `window` came to rest once it was let go: its app can finish the drag a moment after the button comes up.
    func settledFrame(of window: WindowRef) async -> CGRect? {
        var last = frame(of: window)
        for _ in 0..<8 {
            guard last != nil, (try? await Task.sleep(for: .milliseconds(25))) != nil else { return nil }
            let now = frame(of: window)
            if let now, let last, Self.matches(now, last) { return now }
            last = now
        }
        return last
    }
}
