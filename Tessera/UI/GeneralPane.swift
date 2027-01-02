import SwiftUI
import TesseraCore

struct GeneralPane: View {
    @Bindable var model: SettingsModel
    @State private var login = LoginItem()
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.settingsHighlight) private var highlight
    private let access = TriggerAccess.shared
    /// `SystemLanguageModel.isAvailable` is IPC: read off main, never in `body`.
    private var assistantAvailable: Bool { AssistantAvailability.shared.isAvailable }
    @State var menuItemsExpanded = false

    private static let menuItemAnchors: Set<String> = [
        "Status line", "Undo Last Move", "Redo Last Move", "What Just Happened?", "Tile All Windows", "Restore My Desk", "Layouts submenu",
        "Snap Front Window submenu",
        "Columns submenu", "Don’t Tile the front app", "Pause Automatic Tiling", "Shortcuts…", "Check for Updates…",
    ]

    private var shownMenuItemCount: Int {
        let items = model.settings.menuBarItems
        return [items.statusLine, items.undo, items.redo, items.explain, items.tileAll, items.restoreDesk, items.layoutsSubmenu,
                items.snapSubmenu, items.columnsSubmenu,
                items.dontTile, items.pauseTiling, items.shortcuts, items.checkForUpdates].count(where: \.self)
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
                    set: { login.set($0, in: model) }
                ))
                .settingAnchor("Launch at login")
                LoginItemNotes(login: login)
            } header: {
                Text("Startup")
            }

            Section {
                Toggle("Keep Settings on top", isOn: $model.settings.keepsSettingsOnTop)
                    .settingAnchor("Keep Settings on top")
                if SettingsAssistant.supportsOS {
                    Toggle("Understand searches with Apple Intelligence", isOn: $model.settings.searchUsesAppleIntelligence)
                        .disabled(!assistantAvailable && !model.settings.searchUsesAppleIntelligence)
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
                    Toggle("Status line", isOn: $model.settings.menuBarItems.statusLine).settingAnchor("Status line")
                    Toggle("Undo Last Move", isOn: $model.settings.menuBarItems.undo).settingAnchor("Undo Last Move")
                    Toggle("Redo Last Move", isOn: $model.settings.menuBarItems.redo).settingAnchor("Redo Last Move")
                    Toggle("What Just Happened?", isOn: $model.settings.menuBarItems.explain).settingAnchor("What Just Happened?")
                    Toggle("Tile All Windows", isOn: $model.settings.menuBarItems.tileAll).settingAnchor("Tile All Windows")
                    Toggle("Restore My Desk", isOn: $model.settings.menuBarItems.restoreDesk).settingAnchor("Restore My Desk")
                    Toggle("Layouts submenu", isOn: $model.settings.menuBarItems.layoutsSubmenu).settingAnchor("Layouts submenu")
                        .help("Shows once you have saved a layout in Splits.")
                    Toggle("Snap Front Window submenu", isOn: $model.settings.menuBarItems.snapSubmenu).settingAnchor("Snap Front Window submenu")
                    Toggle("Columns submenu", isOn: $model.settings.menuBarItems.columnsSubmenu).settingAnchor("Columns submenu")
                    Toggle("Don’t Tile the front app", isOn: $model.settings.menuBarItems.dontTile).settingAnchor("Don’t Tile the front app")
                    Toggle("Pause Automatic Tiling", isOn: $model.settings.menuBarItems.pauseTiling).settingAnchor("Pause Automatic Tiling")
                    Toggle("Shortcuts…", isOn: $model.settings.menuBarItems.shortcuts).settingAnchor("Shortcuts…")
                    Toggle("Check for Updates…", isOn: $model.settings.menuBarItems.checkForUpdates).settingAnchor("Check for Updates…")
                } label: {
                    HStack {
                        Text("Customise menu items")
                        Spacer()
                        Text("\(shownMenuItemCount) of 13 shown")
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

            PrivacySection()

            ResetSection(changes: SettingsAssistant.supportsOS
                         ? "Turns off Launch at login, Apple Intelligence search and crash reports. You’ll lose your menu bar icon and menu item choices, and Settings stays on top again."
                         : "Turns off Launch at login and crash reports. You’ll lose your menu bar icon and menu item choices, and Settings stays on top again.") {
                var next = model.settings
                next.settingsWindowOnTop = nil
                next.showMenuBarIcon = true
                next.menuBarIcon = .tiles
                next.menuBarItems = TesseraSettings.newInstall.menuBarItems
                next.searchUsesAppleIntelligence = TesseraSettings.defaults.searchUsesAppleIntelligence
                model.settings = next
                if model.settings.launchAtLogin { login.set(false, in: model) }
                UserDefaults.standard.set(false, forKey: Diagnostics.consentKey)
                Diagnostics.setAllowed(false)
            }
        }
        .formStyle(.grouped)
        .onChange(of: highlight, initial: true) { _, id in
            if let id, Self.menuItemAnchors.contains(where: { id == "general/\($0)" }) { menuItemsExpanded = true }
        }
        .onChange(of: appearsActive) { _, active in
            // Coming back from System Settings: Login Items approval may have changed.
            if active { login.requestStatus() }
        }
        .task(id: appearsActive) {
            if appearsActive, SettingsAssistant.supportsOS { await AssistantAvailability.shared.refresh() }
        }
        // The system owns the truth: the person may have removed Tessera from Login Items. Leaving the pane cancels
        // the read, and an edit made while it runs wins over its answer.
        .task(id: login.statusRequest) { await login.refresh(model) }
    }
}

#Preview {
    GeneralPane(model: SettingsModel())
}
