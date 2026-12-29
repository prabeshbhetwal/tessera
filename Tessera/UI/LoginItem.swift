import os
import ServiceManagement
import SwiftUI
import TesseraCore

/// The one way Tessera changes its login item, for Settings › General and the end of setup. macOS owns the truth, so the
/// switch shows what it says and a refusal is reported.
@MainActor @Observable
final class LoginItem {
    private(set) var error: String?
    /// What the change that failed asked for.
    private var wanted = false
    /// `SMAppService.status` is IPC: read off main, never in a view's `body`.
    private(set) var needsApproval = false
    /// Bumped to read the status again: on appearance, after an edit and on return from System Settings.
    private(set) var statusRequest = 0
    /// Replaced by the native checks, which must not touch this Mac's login items.
    @ObservationIgnored var change: (Bool) throws -> Void = { on in
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
    /// Replaced by the native checks; nil asks macOS.
    @ObservationIgnored var readStatus: (@Sendable () async -> SMAppService.Status)?
    private static let log = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "settings-ui")

    func set(_ on: Bool, in model: SettingsModel) {
        model.invalidateLoginStatus()
        do {
            try change(on)
            model.settings.launchAtLogin = on
            error = nil
            if !on { needsApproval = false }
        } catch {
            Self.log.error("Login item change failed: \(error.localizedDescription, privacy: .private)")
            wanted = on
            self.error = "Couldn’t change the login item. Try again, or check Login Items in System Settings."
        }
        // Whether macOS wants approval, and after a refusal what is really set, read off main.
        requestStatus()
    }

    func requestStatus() { statusRequest += 1 }

    func refresh(_ model: SettingsModel) async {
        let read = if let readStatus { await model.refreshLoginStatus(read: readStatus) } else { await model.refreshLoginStatus() }
        guard let status = read else { return }
        needsApproval = status == .requiresApproval
        // It took after all: the switch shows that, so the error would contradict it.
        if model.settings.launchAtLogin == wanted { error = nil }
    }
}

/// What went wrong with the login item, or what macOS still wants, under its switch.
struct LoginItemNotes: View {
    let login: LoginItem

    var body: some View {
        if let error = login.error { Callout(.warning, error) { button } }
        if login.needsApproval {
            Callout(.warning, "Approve Tessera in System Settings › General › Login Items.") { button }
        }
    }

    private var button: some View {
        Button("Open Login Items") {
            NotificationCenter.default.post(name: Permissions.willOpenSystemPrompt, object: nil)
            SMAppService.openSystemSettingsLoginItems()
        }
        .controlSize(.small)
    }
}
