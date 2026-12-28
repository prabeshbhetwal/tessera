import AppKit

/// "Keep Settings on top" floats Settings above ordinary windows, but never above System Settings or a permission
/// prompt: those ask for something, and Settings would hide the answer.
struct SettingsWindowLevel {
    static let systemApps: Set<String> = [
        "com.apple.systempreferences",
        // The agents that draw permission and password prompts.
        "com.apple.accessibility.universalAccessAuthWarn", "com.apple.UserNotificationCenter",
        "com.apple.SecurityAgent", "com.apple.LocalAuthentication.UIAgent", "com.apple.coreservices.uiagent",
    ]

    /// How long a prompt Tessera asked for may take to appear before Settings stops waiting for it.
    static let patience: TimeInterval = 10

    private(set) var yielding = false
    /// The prompt Tessera asked for, until an app comes forward: a prompt can show, or never show, without that.
    private var awaited: (since: Date, shown: Bool)?
    var isWaiting: Bool { awaited != nil }

    /// Tessera is about to open System Settings or a permission prompt, which may take a moment to come forward.
    mutating func systemPromptWillOpen(now: Date = Date()) {
        yielding = true
        awaited = (now, false)
    }

    /// Checked regularly while `isWaiting`: Settings goes back up once the prompt has gone, or never came.
    mutating func looked(promptOnScreen: Bool, now: Date = Date()) {
        guard let awaited else { return }
        if promptOnScreen {
            self.awaited = (awaited.since, true)
        } else if awaited.shown || now.timeIntervalSince(awaited.since) >= Self.patience {
            settle(yielding: false)
        }
    }

    /// Another app, or Tessera itself, came to the front.
    mutating func activated(_ bundleID: String?) { settle(yielding: bundleID.map(Self.systemApps.contains) ?? false) }
    /// The person went back to the Settings window.
    mutating func settingsBecameKey() { settle(yielding: false) }

    private mutating func settle(yielding: Bool) {
        self.yielding = yielding
        awaited = nil
    }

    /// Whether System Settings or a prompt has a window on screen. Window owners need no permission to read.
    static func isPromptOnScreen() -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        let owners = Set((windows ?? []).compactMap { $0[kCGWindowOwnerPID as String] as? pid_t })
        return owners.contains { pid in
            NSRunningApplication(processIdentifier: pid)?.bundleIdentifier.map(systemApps.contains) ?? false
        }
    }

    func level(keepsOnTop: Bool) -> NSWindow.Level { keepsOnTop && !yielding ? .floating : .normal }
}
