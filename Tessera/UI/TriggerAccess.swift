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

    var state: State {
        didSet { if state == .working { repairFailed = false } }
    }
    private(set) var repairFailed = false
    @ObservationIgnored private var isRepairing = false
    /// Tries the trigger again and writes `state`. Set by `AppDelegate`.
    @ObservationIgnored var recheck: () -> Void = {}
    @ObservationIgnored private let reset: @Sendable () async -> Int32

    init(state: State = Permissions.isAccessibilityTrusted ? .working : .missing,
         reset: @escaping @Sendable () async -> Int32 = TriggerAccess.resetAccessibility) {
        self.state = state
        self.reset = reset
    }

    /// Clears a stale Accessibility entry, then asks for the permission again. False when macOS refused the reset.
    /// Leaves the permission alone when the trigger has started working since Fix Permission was offered.
    @discardableResult
    func repair() async -> Bool {
        guard !isRepairing else { return false }
        isRepairing = true
        defer { isRepairing = false }
        repairFailed = false
        recheck()
        guard state != .working else { return true }
        let status = await reset()
        guard status == 0 else {
            Self.log.error("Accessibility reset failed with status \(status)")
            repairFailed = true
            return false
        }
        Permissions.promptAccessibility(freshPrompt: true)
        return true
    }

    /// Runs `tccutil reset Accessibility <bundle>` and answers with its exit status, or −1 if it couldn't start.
    private nonisolated static func resetAccessibility() async -> Int32 {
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
