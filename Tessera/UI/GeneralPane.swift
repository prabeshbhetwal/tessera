import os
import ServiceManagement
import SwiftUI
import TesseraCore

struct GeneralPane: View {
    @Bindable var model: SettingsModel
    @State private var loginError: String?
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.settingsHighlight) private var highlight
    private let access = TriggerAccess.shared
    /// `SMAppService.status` and `SystemLanguageModel.isAvailable` are IPC: read off main, never in `body`.
    @State private var loginNeedsApproval = false
    /// Bumped to read the Login Items status again: on appearance, after an edit and on return from System Settings.
    @State private var loginStatusRequest = 0
    private var assistantAvailable: Bool { AssistantAvailability.shared.isAvailable }
    @State private var menuItemsExpanded = false

    private static let log = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "settings-ui")

    private static let menuItemAnchors: Set<String> = [
        "Status line (how to snap)", "What Just Happened?", "Snap Front Window submenu",
        "Columns submenu", "Shortcuts…", "Undo Last Move", "Check for Updates…",
    ]

    private var shownMenuItemCount: Int {
        let items = model.settings.menuBarItems
        return [items.statusLine, items.explain, items.snapSubmenu, items.columnsSubmenu,
                items.shortcuts, items.undo, items.checkForUpdates].filter(\.self).count
    }

    var body: some View {
        Form {
            if access.state != .working || highlight == "general/Accessibility" {
                Section("Permissions") {
                    Group {
                        switch access.state {
                        case .missing:
                            Callout(.warning, "Allow Accessibility to move windows and use Ring gestures.") {
                                Button("Grant Accessibility…") { Permissions.promptAccessibility() }
                            }
                        case .broken:
                            Callout(.warning, access.repairFailed ? TriggerAccess.repairFailedMessage : TriggerAccess.brokenMessage) {
                                Button("Fix Permission") { Task { await access.repair() } }
                                if access.repairFailed {
                                    Button("Open System Settings") { Permissions.openPrivacyPane("Privacy_Accessibility") }
                                }
                            }
                        case .working:
                            Callout(.success, "Accessibility access granted.")
                        }
                    }
                    .settingAnchor("Accessibility")
                }
            }
            Section {
                Toggle("Launch at login", isOn: Binding(
                    get: { model.settings.launchAtLogin },
                    set: { setLaunchAtLogin($0) }
                ))
                .settingAnchor("Launch at login")
                if let loginError { Callout(.warning, loginError) { loginItemsButton } }
                if loginNeedsApproval {
                    Callout(.warning, "Approve Tessera in System Settings › General › Login Items.") { loginItemsButton }
                }
            } header: {
                Text("Startup")
            }

            Section {
                Toggle("Keep Settings on top", isOn: $model.settings.keepsSettingsOnTop)
                    .settingAnchor("Keep Settings on top")
                if SettingsAssistant.supportsOS {
                    Toggle("Understand searches with Apple Intelligence", isOn: $model.settings.searchUsesAppleIntelligence)
                        .disabled(!assistantAvailable)
                        .settingAnchor("Apple Intelligence search")
                }
            } header: {
                InfoHeader("Settings window",
                           info: SettingsAssistant.supportsOS
                               ? "Keep Settings above ordinary windows while you work. Apple Intelligence lets you search Settings in a sentence using the on-device model."
                               : "Keep Settings above ordinary windows while you work.")
            } footer: {
                if SettingsAssistant.supportsOS, !assistantAvailable {
                    Footer("Needs Apple Intelligence, which is off or not ready on this Mac.")
                }
            }

            Section {
                Toggle("Show the menu bar icon", isOn: $model.settings.showMenuBarIcon).settingAnchor("Show the menu bar icon")
                LabeledContent("Icon") {
                    Picker("Icon", selection: $model.settings.menuBarIcon) {
                        ForEach(MenuBarIcon.allCases, id: \.self) { icon in
                            Image(nsImage: icon.image())
                                .accessibilityLabel(icon.displayName)
                                .help(icon.displayName)
                                .tag(icon)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                .disabled(!model.settings.showMenuBarIcon)
                .settingAnchor("Icon")
                Toggle("Show each item’s shortcut", isOn: $model.settings.menuBarItems.shortcutKeys).settingAnchor("Show each item's shortcut")
                    .disabled(!model.settings.showMenuBarIcon)
                DisclosureGroup(isExpanded: $menuItemsExpanded) {
                    Toggle("Status line (how to snap)", isOn: $model.settings.menuBarItems.statusLine).settingAnchor("Status line (how to snap)")
                    Toggle("What Just Happened?", isOn: $model.settings.menuBarItems.explain).settingAnchor("What Just Happened?")
                    Toggle("Snap Front Window submenu", isOn: $model.settings.menuBarItems.snapSubmenu).settingAnchor("Snap Front Window submenu")
                    Toggle("Columns submenu", isOn: $model.settings.menuBarItems.columnsSubmenu).settingAnchor("Columns submenu")
                    Toggle("Shortcuts…", isOn: $model.settings.menuBarItems.shortcuts).settingAnchor("Shortcuts…")
                    Toggle("Undo Last Move", isOn: $model.settings.menuBarItems.undo).settingAnchor("Undo Last Move")
                    Toggle("Check for Updates…", isOn: $model.settings.menuBarItems.checkForUpdates).settingAnchor("Check for Updates…")
                } label: {
                    HStack {
                        Text("Customise menu items")
                        Spacer()
                        Text("\(shownMenuItemCount) of 7 shown")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .disabled(!model.settings.showMenuBarIcon)
            } header: {
                InfoHeader("Menu bar", info: "Choose the menu bar icon and which menu items appear. Settings… and Quit are always shown.")
            } footer: {
                if !model.settings.showMenuBarIcon {
                    Footer("To get back here, open Tessera from Spotlight or Finder.")
                } else if !model.settings.hotkeysEnabled {
                    Footer("Shortcuts are paused, so the icon shows a pause badge. Turn them back on in Shortcuts.")
                }
            }

            ResetSection(changes: "Turns off Launch at login and Apple Intelligence search. You’ll lose your menu bar icon and menu item choices, and Settings stays on top again.") {
                var next = model.settings
                next.settingsWindowOnTop = nil
                next.showMenuBarIcon = true
                next.menuBarIcon = .tiles
                next.menuBarItems = MenuBarItems()
                next.searchUsesAppleIntelligence = TesseraSettings.defaults.searchUsesAppleIntelligence
                model.settings = next
                if model.settings.launchAtLogin { setLaunchAtLogin(false) }
            }
        }
        .formStyle(.grouped)
        .onChange(of: highlight, initial: true) { _, id in
            if let id, Self.menuItemAnchors.contains(where: { id == "general/\($0)" }) { menuItemsExpanded = true }
        }
        .onChange(of: appearsActive) { _, active in
            // Coming back from System Settings: Login Items approval may have changed.
            if active { loginStatusRequest += 1 }
        }
        .task(id: appearsActive) {
            if appearsActive, SettingsAssistant.supportsOS { await AssistantAvailability.shared.refresh() }
        }
        // The system owns the truth: the person may have removed Tessera from Login Items. Leaving the pane cancels
        // the read, and an edit made while it runs wins over its answer.
        .task(id: loginStatusRequest) {
            guard let status = await model.refreshLoginStatus() else { return }
            loginNeedsApproval = status == .requiresApproval
        }
    }

    private var loginItemsButton: some View {
        Button("Open Login Items") {
            NotificationCenter.default.post(name: Permissions.willOpenSystemPrompt, object: nil)
            SMAppService.openSystemSettingsLoginItems()
        }
            .controlSize(.small)
    }

    private func setLaunchAtLogin(_ on: Bool) {
        model.invalidateLoginStatus()
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            model.settings.launchAtLogin = on
            loginError = nil
            if !on { loginNeedsApproval = false }
            // Whether macOS wants approval, read off main once the change is made.
            loginStatusRequest += 1
        } catch {
            Self.log.error("Login item change failed: \(error.localizedDescription, privacy: .private)")
            loginError = "Couldn’t change the login item. Try again, or check Login Items in System Settings."
        }
    }
}

#Preview {
    GeneralPane(model: SettingsModel())
}
