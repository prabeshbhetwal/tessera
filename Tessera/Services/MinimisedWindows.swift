import AppKit
import ApplicationServices
import os

/// Windows minimised out of a side-by-side group while `minimiseFillsGap` is on, so the rest covered their space. Each
/// is watched until it is restored, closed or its app quits; on restore, `onRestored` gets it with the windows it left
/// and their display, so it can be tiled back in.
///
/// Shares one `AXObserver` and run-loop source per PID, using a weak refcon box and `deinit` teardown so callbacks
/// can never UAF if this tracker is dropped.
@MainActor
final class MinimisedWindows {
    var onRestored: ((_ window: WindowRef, _ others: [WindowRef], _ displayKey: String) -> Void)?
    var onClosed: ((WindowRef) -> Void)?

    private struct Entry {
        let window: WindowRef
        let others: [WindowRef]
        let displayKey: String
    }

    private struct PIDObserver {
        let observer: AXObserver
        let refconBox: AXWeakBox<MinimisedWindows>
        var elements: [AXUIElement]
    }

    private static let notifications = [kAXWindowDeminiaturizedNotification, kAXUIElementDestroyedNotification]
    private var entries: [Entry] = []
    private var observersByPID: [pid_t: PIDObserver] = [:]
    private let activeRegistrations = OSAllocatedUnfairLock<[pid_t: AXObserverRegistration]>(initialState: [:])

    deinit {
        let remaining = activeRegistrations.withLock { state -> [AXObserverRegistration] in
            let values = Array(state.values)
            state.removeAll()
            return values
        }
        AXObserverCleanup.invalidateFromDeinit(remaining)
    }

    /// Watches `window`, just minimised out of `others` on the display with this storage key.
    func add(_ window: WindowRef, others: [WindowRef], displayKey: String) {
        forget { $0 == window }
        let pid = window.pid
        let isNewObserver: Bool
        var pidObserver: PIDObserver
        if let existing = observersByPID[pid] {
            isNewObserver = false
            pidObserver = existing
        } else {
            var created: AXObserver?
            guard AXObserverCreate(pid, minimisedWindowCallback, &created) == .success, let observer = created else { return }
            isNewObserver = true
            pidObserver = PIDObserver(observer: observer, refconBox: AXWeakBox(self), elements: [])
        }
        let refcon = Unmanaged.passUnretained(pidObserver.refconBox).toOpaque()
        AXUIElementSetMessagingTimeout(window.element, 0.3)  // as `SplitWatcher`: a hung app never stalls the main thread
        let added = Self.notifications.filter {
            AXObserverAddNotification(pidObserver.observer, window.element, $0 as CFString, refcon) == .success
        }
        guard !added.isEmpty else { return }  // gone already: nothing would ever restore it
        if isNewObserver {
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(pidObserver.observer), .commonModes)
        }
        pidObserver.elements.append(window.element)
        observersByPID[pid] = pidObserver
        syncRegistration(for: pid, observer: pidObserver)
        entries.append(Entry(window: window, others: others, displayKey: displayKey))
    }

    /// Stops watching the windows of an app that quit.
    func forget(pid: pid_t) { forget { $0.pid == pid } }
    func forget(window: WindowRef) { forget { $0 == window } }
    func forgetAll() { forget { _ in true } }

    private func forget(where matches: (WindowRef) -> Bool) {
        var matched = false
        for entry in entries where matches(entry.window) {
            matched = true
            let pid = entry.window.pid
            guard var pidObserver = observersByPID[pid] else { continue }
            for name in Self.notifications {
                AXObserverRemoveNotification(pidObserver.observer, entry.window.element, name as CFString)
            }
            if let index = pidObserver.elements.firstIndex(where: { CFEqual($0, entry.window.element) }) {
                pidObserver.elements.remove(at: index)
            }
            if pidObserver.elements.isEmpty {
                observersByPID.removeValue(forKey: pid)
                let registration = activeRegistrations.withLock { $0.removeValue(forKey: pid) }
                    ?? AXObserverRegistration(observer: pidObserver.observer, elements: [],
                                              notifications: Self.notifications, refconBox: pidObserver.refconBox)
                let source = AXObserverGetRunLoopSource(registration.observer)
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
                CFRunLoopSourceInvalidate(source)
                withExtendedLifetime(registration.refconBox) {}
            } else {
                observersByPID[pid] = pidObserver
                syncRegistration(for: pid, observer: pidObserver)
            }
        }
        if matched { entries.removeAll { matches($0.window) } }
    }

    private func syncRegistration(for pid: pid_t, observer: PIDObserver) {
        let registration = AXObserverRegistration(
            observer: observer.observer, elements: observer.elements,
            notifications: Self.notifications, refconBox: observer.refconBox)
        activeRegistrations.withLock { $0[pid] = registration }
    }

    /// Restored or closed: either way the window is no longer waiting.
    fileprivate func handle(_ notification: String, element: AXUIElement) {
        guard let entry = entries.first(where: { CFEqual($0.window.element, element) }) else { return }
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

/// AX calls this on the main run loop, where `add` puts every observer's source; `refcon` is the weak box.
private func minimisedWindowCallback(_: AXObserver, _ element: AXUIElement, _ notification: CFString,
                                     _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let box = Unmanaged<AXWeakBox<MinimisedWindows>>.fromOpaque(refcon).takeUnretainedValue()
    let name = notification as String
    nonisolated(unsafe) let element = element  // never leaves the main thread this callback runs on
    MainActor.assumeIsolated {
        box.owner?.handle(name, element: element)
    }
}
