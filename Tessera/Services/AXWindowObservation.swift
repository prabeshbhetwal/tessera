import ApplicationServices
import Foundation
import os

/// The same PID always uses the same serial lane. A hung app can delay its own registrations, but
/// cannot stall AppKit, and the number of concurrent AX registration calls is bounded.
final class AXWindowObservation: Sendable {
    private static let lanes = (0..<4).map {
        DispatchQueue(label: "com.prabeshbhetwal.Tessera.ax-observers.\($0)", qos: .userInitiated)
    }
    private struct State {
        var stopped = false
        var registration: AXObserverRegistration?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let lane: DispatchQueue
    private typealias Delivery = @MainActor @Sendable (String, AXUIElement) -> Void
    private let deliver: Delivery

    init(pid: pid_t, windows: [WindowRef], notifications: [String],
         initialNotice: (@Sendable (WindowRef) -> String?)? = nil,
         deliver: @escaping @MainActor @Sendable (String, AXUIElement) -> Void) {
        lane = Self.lanes[Int(UInt32(bitPattern: pid) % UInt32(Self.lanes.count))]
        self.deliver = deliver
        lane.async { [self] in
            guard !isStopped else { return }
            register(pid: pid, windows: windows, notifications: notifications)
            // Reconcile after subscribing, including when an app refused registration: the window may
            // already have restored while its reservation waited for a verified placement.
            if let initialNotice {
                for window in windows where !isStopped {
                    if let notice = initialNotice(window) {
                        DispatchQueue.main.async { [self] in receive(notice, element: window.element) }
                    }
                }
            }
        }
    }

    private func register(pid: pid_t, windows: [WindowRef], notifications: [String]) {
        var created: AXObserver?
        guard AXObserverCreate(pid, tesseraWindowObservationCallback, &created) == .success,
              let observer = created else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        var added: [AXUIElement] = []
        for window in windows {
            guard !isStopped else { break }
            let element = window.element
            AXUIElementSetMessagingTimeout(element, 0.3)
            var registered = false
            for name in notifications {
                guard !isStopped else { break }
                if AXObserverAddNotification(observer, element, name as CFString, refcon) == .success {
                    registered = true
                }
            }
            if registered { added.append(element) }
        }
        let registration = AXObserverRegistration(observer: observer, elements: added, notifications: notifications,
                                                  refconBox: self)
        let attached = state.withLock { state in
            guard !state.stopped, !registration.elements.isEmpty else { return false }
            state.registration = registration
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(registration.observer), .commonModes)
            return true
        }
        if !attached { AXObserverCleanup.invalidate(registration) }
    }

    private var isStopped: Bool { state.withLock { $0.stopped } }

    func stop() {
        let registration = state.withLock { state in
            state.stopped = true
            defer { state.registration = nil }
            return state.registration
        }
        if let registration {
            let source = AXObserverGetRunLoopSource(registration.observer)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            lane.async {
                AXObserverCleanup.invalidate(registration)
                // Keep the raw refcon alive through any main-thread callback already in progress.
                DispatchQueue.main.async { withExtendedLifetime(registration.refconBox) {} }
            }
        }
    }

    @MainActor func receive(_ name: String, element: AXUIElement) {
        guard !isStopped else { return }
        deliver(name, element)
    }
}

private func tesseraWindowObservationCallback(_: AXObserver, _ element: AXUIElement, _ name: CFString,
                                              _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let observation = Unmanaged<AXWindowObservation>.fromOpaque(refcon).takeUnretainedValue()
    let notification = name as String
    nonisolated(unsafe) let element = element
    MainActor.assumeIsolated { observation.receive(notification, element: element) }
}
