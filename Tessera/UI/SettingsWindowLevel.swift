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

    private(set) var yielding = false

    /// Tessera is about to open System Settings or a permission prompt, which may take a moment to come forward.
    mutating func systemPromptWillOpen() { yielding = true }
    /// Another app, or Tessera itself, came to the front.
    mutating func activated(_ bundleID: String?) { yielding = bundleID.map(Self.systemApps.contains) ?? false }
    /// The person went back to the Settings window.
    mutating func settingsBecameKey() { yielding = false }

    func level(keepsOnTop: Bool) -> NSWindow.Level { keepsOnTop && !yielding ? .floating : .normal }
}
