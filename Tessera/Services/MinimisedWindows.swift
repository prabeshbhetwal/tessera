import AppKit
import ApplicationServices
import os

/// Windows minimised out of a side-by-side group while `minimiseFillsGap` is on, so the rest covered their space. Each
/// is watched until it is restored, closed or its app quits; on restore, `onRestored` gets it with the windows it left
/// and their display, so it can be tiled back in.
///
/// Each reservation owns its observer, so queued callbacks from an earlier reservation cannot act on a re-add
/// of the same window. Registration and teardown use the same serial lane for all windows of an app.
@MainActor
final class MinimisedWindows {
    var onRestored: ((_ window: WindowRef, _ others: [WindowRef], _ displayKey: String) -> Void)?
    var onClosed: ((WindowRef) -> Void)?

    private struct Entry {
        let window: WindowRef
        let others: [WindowRef]
        let displayKey: String
        let generation: UUID
    }

    private static let notifications = [kAXWindowDeminiaturizedNotification, kAXUIElementDestroyedNotification]
    private var entries: [Entry] = []
    var initialNotice: @Sendable (WindowRef) -> String? = { window in
        var owner: pid_t = 0
        guard window.pid > 0, AXUIElementGetPid(window.element, &owner) == .success, owner == window.pid else { return nil }
        AXUIElementSetMessagingTimeout(window.element, 0.3)
        // A failed probe leaves the reservation intact. Only a definite restore is synthesised here.
        return AX.bool(window.element, kAXMinimizedAttribute) == false ? kAXWindowDeminiaturizedNotification : nil
    }
    private let observations = OSAllocatedUnfairLock(initialState: [UUID: AXWindowObservation]())

    deinit { observations.withLock { Array($0.values) }.forEach { $0.stop() } }

    func add(_ window: WindowRef, others: [WindowRef], displayKey: String) {
        forget(window: window)
        let generation = UUID()
        entries.append(Entry(window: window, others: others, displayKey: displayKey, generation: generation))
        let observation = AXWindowObservation(pid: window.pid, windows: [window], notifications: Self.notifications,
                                              initialNotice: initialNotice) { [weak self] name, element in
            self?.handle(name, element: element, generation: generation)
        }
        observations.withLock { $0[generation] = observation }
    }

    func isWatching(_ window: WindowRef) -> Bool { entries.contains { $0.window == window } }

    func forget(pid: pid_t) { forget { $0.pid == pid } }
    func forget(window: WindowRef) { forget { $0 == window } }
    func forgetAll() { forget { _ in true } }

    private func forget(where matches: (WindowRef) -> Bool) {
        let removed = entries.filter { matches($0.window) }
        guard !removed.isEmpty else { return }
        entries.removeAll { matches($0.window) }
        for entry in removed {
            observations.withLock { $0.removeValue(forKey: entry.generation) }?.stop()
        }
    }

    /// Restored or closed: either way the window is no longer waiting.
    private func handle(_ notification: String, element: AXUIElement, generation: UUID) {
        guard let entry = entries.first(where: { $0.generation == generation && CFEqual($0.window.element, element) }) else { return }
        forget { $0 == entry.window }
        switch notification {
        case kAXWindowDeminiaturizedNotification:
            onRestored?(entry.window, entry.others, entry.displayKey)
        case kAXUIElementDestroyedNotification:
            onClosed?(entry.window)
        default: break
        }
    }
}
