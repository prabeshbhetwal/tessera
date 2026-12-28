import AppKit
import Observation
import os

/// Whether Tessera can use its trigger: one answer for setup, Settings and the menu bar. Only `AppDelegate` writes
/// it, after it has tried the event tap, so nothing says access is fine while the trigger is dead.
@MainActor @Observable
final class TriggerAccess {
    enum State {
        /// Accessibility isn't allowed.
        case missing
        /// Accessibility reads as allowed, but macOS refused the event tap.
        case broken
        case working
    }

    static let shared = TriggerAccess()
    static let brokenMessage = "Allowed, but Tessera can’t read the trigger. macOS may need this permission refreshed after an update. Reset it, then allow Tessera again."
    static let repairFailedMessage = "Tessera couldn’t reset the permission. Open System Settings, remove Tessera from Accessibility, then allow it again."
    private static let log = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "permissions")

    var state: State
    private(set) var repairFailed = false

    init(state: State = Permissions.isAccessibilityTrusted ? .working : .missing) {
        self.state = state
    }

    /// Clears a stale Accessibility entry, then asks for the permission again. False when macOS refused the reset.
    @discardableResult
    func repair() async -> Bool {
        repairFailed = false
        let status = await Self.resetAccessibility()
        guard status == 0 else {
            Self.log.error("Accessibility reset failed with status \(status)")
            repairFailed = true
            return false
        }
        Permissions.promptAccessibility(freshPrompt: true)
        return true
    }

    /// Runs `tccutil reset Accessibility <bundle>` and answers with its exit status, or −1 if it couldn't start.
    private static func resetAccessibility() async -> Int32 {
        await withCheckedContinuation { done in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = ["reset", "Accessibility", Bundle.main.bundleIdentifier ?? "com.prabeshbhetwal.Tessera"]
            process.terminationHandler = { done.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                done.resume(returning: -1)
            }
        }
    }
}
