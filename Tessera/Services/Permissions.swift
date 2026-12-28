import AppKit
import ApplicationServices
import CoreGraphics

/// TCC permission checks. Accessibility is required; Screen Recording only powers thumbnails.
@MainActor
enum Permissions {
    /// Posted just before Tessera opens System Settings or a permission prompt, so its own windows don't cover it.
    nonisolated static let willOpenSystemPrompt = Notification.Name("TesseraWillOpenSystemPrompt")

    #if DEBUG
    // The hosted app smoke can exercise denial even when its runner already has Accessibility.
    private static let fixtureDeniesAccessibility = ProcessInfo.processInfo.arguments.contains("--tessera-fixture-deny-accessibility")
    #endif

    static var isAccessibilityTrusted: Bool {
        #if DEBUG
        if fixtureDeniesAccessibility { return false }
        #endif
        return AXIsProcessTrusted()
    }

    private static var askedAccessibility = false
    private static var askedScreenCapture = false

    /// First call shows the system prompt, which also adds Tessera to the list. macOS shows that prompt
    /// only once, so later calls open System Settings › Accessibility instead of silently doing nothing.
    /// `freshPrompt` forces the prompt again (after `tccutil reset`, when macOS will show it once more).
    static func promptAccessibility(freshPrompt: Bool = false) {
        guard !askedAccessibility || freshPrompt else {
            openPrivacyPane("Privacy_Accessibility")
            return
        }
        askedAccessibility = true
        NotificationCenter.default.post(name: willOpenSystemPrompt, object: nil)
        // Literal value of kAXTrustedCheckOptionPrompt; avoids touching a C global.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Opens a pane under System Settings › Privacy & Security.
    static func openPrivacyPane(_ anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
        NotificationCenter.default.post(name: willOpenSystemPrompt, object: nil)
        NSWorkspace.shared.open(url)
    }

    @MainActor
    private final class AccessibilityObservationState {
        var lastTrusted: Bool?
        var pending: Task<Void, Never>?

        init(lastTrusted: Bool?) {
            self.lastTrusted = lastTrusted
        }

        func sync(trusted: Bool?) {
            lastTrusted = trusted
        }
    }

    private struct WeakObservation {
        let tokenID: ObjectIdentifier
        weak var state: AccessibilityObservationState?
    }

    private static var accessibilityObservations: [WeakObservation] = []

    /// Calls `onChange` when the fresh trust value changes after the system reports an Accessibility change.
    /// The value lags the notification, so it is re-read 250 ms later. Keep the token to stay subscribed.
    static func observeAccessibility(_ onChange: @escaping @MainActor (Bool) -> Void) -> NSObjectProtocol {
        accessibilityObservations.removeAll { $0.state == nil }
        let state = AccessibilityObservationState(lastTrusted: isAccessibilityTrusted)
        let token = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [state] _ in
            MainActor.assumeIsolated {
                state.pending?.cancel()
                state.pending = Task { @MainActor [weak state] in
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    guard let state, !Task.isCancelled else { return }
                    state.pending = nil
                    let trusted = isAccessibilityTrusted
                    guard trusted != state.lastTrusted else { return }
                    state.lastTrusted = trusted
                    onChange(trusted)
                }
            }
        }
        accessibilityObservations.append(WeakObservation(tokenID: ObjectIdentifier(token), state: state))
        return token
    }

    /// Synchronizes an observer's deduplication baseline after an out-of-band trust transition (such as live
    /// event-tap revocation or failure). Keep a scheduled notification check so a delayed tap-loss callback
    /// cannot discard a restoration notification. Pass `nil` to force the next check to deliver live trust.
    static func syncAccessibilityTrust(_ trusted: Bool?, for observer: NSObjectProtocol? = nil) {
        accessibilityObservations.removeAll { $0.state == nil }
        let targetID = observer.map { ObjectIdentifier($0) }
        for entry in accessibilityObservations {
            if let targetID, entry.tokenID != targetID { continue }
            entry.state?.sync(trusted: trusted)
        }
    }

    static var isScreenCaptureAllowed: Bool { CGPreflightScreenCaptureAccess() }

    /// Same pattern as `promptAccessibility`: the system prompt once, then the Screen Recording pane.
    /// A grant only takes effect after macOS relaunches Tessera ("Quit & Reopen"); setup resumes there.
    static func requestScreenCapture() {
        guard !askedScreenCapture else {
            openPrivacyPane("Privacy_ScreenCapture")
            return
        }
        askedScreenCapture = true
        NotificationCenter.default.post(name: willOpenSystemPrompt, object: nil)
        if !CGRequestScreenCaptureAccess(), !isScreenCaptureAllowed {
            // Already decided before this launch: no prompt appears, so go straight to the pane.
            openPrivacyPane("Privacy_ScreenCapture")
        }
    }
}
