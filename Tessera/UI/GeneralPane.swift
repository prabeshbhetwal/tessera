import os
import ServiceManagement
import SwiftUI
import TesseraCore

struct GeneralPane: View {
    @Bindable var model: SettingsModel
    @State private var loginError: String?
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.settingsHighlight) private var highlight
    @State private var needsAccessibility = false
    /// Read once per appearance; `SMAppService.status` and `SystemLanguageModel.isAvailable` are IPC and must never run in `body`.
    @State private var loginNeedsApproval = false
    @State private var assistantAvailable = false
    @State private var menuItemsExpanded = false

    private static let log = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "settings-ui")
    /// The on-device model ships with macOS 26; earlier systems can never enable the assistant.
    private static let supportsAppleIntelligenceOS = ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0))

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
            if needsAccessibility || highlight == "general/Accessibility" {
                Section("Permissions") {
                    if needsAccessibility {
                        Callout(.warning, "Allow Accessibility to move windows and use Ring gestures.") {
                            Button("Grant Accessibility…") { Permissions.promptAccessibility() }
                        }
                        .settingAnchor("Accessibility")
                    } else {
                        Callout(.success, "Accessibility access granted.").settingAnchor("Accessibility")
                    }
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
                if Self.supportsAppleIntelligenceOS {
                    Toggle("Understand searches with Apple Intelligence", isOn: $model.settings.searchUsesAppleIntelligence)
                        .disabled(!assistantAvailable)
                        .settingAnchor("Apple Intelligence search")
                }
            } header: {
                InfoHeader("Settings window",
                           info: Self.supportsAppleIntelligenceOS
                               ? "Keep Settings above ordinary windows while you work. Apple Intelligence lets you search Settings in a sentence using the on-device model."
                               : "Keep Settings above ordinary windows while you work.")
            } footer: {
                if Self.supportsAppleIntelligenceOS, !assistantAvailable {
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

            ResetSection(changes: "Turns off Launch at login and restores the default menu bar and Settings window preferences.") {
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
            if active {
                needsAccessibility = !Permissions.isAccessibilityTrusted
                assistantAvailable = SettingsAssistant.isAvailable
            }
        }
        .onAppear {
            needsAccessibility = !Permissions.isAccessibilityTrusted
            assistantAvailable = SettingsAssistant.isAvailable
        }
        .task {
            // The system owns the truth: the user may have removed Tessera from Login Items. Read over XPC, off main.
            let status = await Task.detached(priority: .userInitiated) { SettingsModel.readLoginItemStatus() }.value
            loginNeedsApproval = status == .requiresApproval
            model.settings.launchAtLogin = SettingsModel.currentLoginItemPreference(fallback: model.settings.launchAtLogin, status: status)
        }
    }

    private var loginItemsButton: some View {
        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
            .controlSize(.small)
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            model.settings.launchAtLogin = on
            loginError = nil
            loginNeedsApproval = SMAppService.mainApp.status == .requiresApproval
        } catch {
            Self.log.error("Login item change failed: \(error.localizedDescription, privacy: .private)")
            loginError = "Couldn’t change the login item. Try again, or check Login Items in System Settings."
        }
    }
}

#Preview {
    GeneralPane(model: SettingsModel())
}
