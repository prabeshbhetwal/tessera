import SwiftUI
import TesseraCore

struct SettingsGeneralEffect: View {
    let settings: TesseraSettings
    let anchor: String?
    @ObservedObject private var updates = UpdateService.shared

    private var items: MenuBarItems { settings.menuBarItems }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch anchor {
            case "Launch at login":
                SettingsEffect(summary: "macOS opens Tessera when you sign in if its Login Item is approved.",
                               facts: [.init("Launch at login", SettingsEffect.onOff(settings.launchAtLogin))])
            case "Keep Settings on top":
                windowLevels
                SettingsEffect(summary: settings.keepsSettingsOnTop
                    ? "The Settings window floats above ordinary windows."
                    : "The Settings window follows normal window ordering.",
                    facts: [.init("Window level", settings.keepsSettingsOnTop ? "Floating" : "Normal")])
            case "Apple Intelligence search":
                SettingsEffect(summary: "On supported Macs, Apple's on-device model can interpret a sentence in Settings search.",
                    facts: [.init("Search", searchMode)])
            case "Restore Defaults":
                SettingsEffect(summary: "Resets Startup, Settings window, menu bar and menu items.",
                    facts: [.init("After restoring", "Floating Settings, Tiles icon, all menu items shown and launch at login off")])
            default:
                if settings.showMenuBarIcon { menuPreview }
                menuEffect
            }
        }
    }

    private var searchMode: String {
        guard settings.searchUsesAppleIntelligence else { return "Local matching" }
        return SettingsAssistant.isAvailable ? "Local matching and Apple Intelligence" : "Local matching · Apple Intelligence unavailable"
    }

    private var windowLevels: some View {
        SettingsEffectCard {
            ZStack {
                window("App window", symbol: "macwindow")
                    .offset(x: 16, y: -13)
                    .zIndex(settings.keepsSettingsOnTop ? 0 : 1)
                window("Settings", symbol: "gearshape")
                    .offset(x: -16, y: 13)
                    .zIndex(settings.keepsSettingsOnTop ? 1 : 0)
            }
            .frame(maxWidth: .infinity, minHeight: 100)
        }
        .accessibilityHidden(true)
    }

    private func window(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .frame(width: 120, height: 60, alignment: .topLeading)
            .padding(7)
            .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.quaternary) }
            .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
    }

    private var menuPreview: some View {
        SettingsEffectCard {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Image(nsImage: settings.menuBarIcon.image(paused: !settings.hotkeysEnabled, updateWaiting: updates.updateWaiting))
                        .accessibilityHidden(true)
                    Text("Tessera menu").font(.caption.weight(.semibold))
                }
                Divider()
                if items.statusLine {
                    Text("Hold \(ModifierKey.describe(settings.trigger.keyCodes)) to snap")
                        .foregroundStyle(.secondary)
                }
                if !settings.hotkeysEnabled { menuRow("Hotkeys Off") }
                if items.explain { menuRow("What Just Happened?", key: shortcut(for: .explain)) }
                if items.snapSubmenu { menuRow("Snap Front Window", submenu: true) }
                if items.columnsSubmenu { menuRow("Columns", submenu: true) }
                menuRow("Settings…", key: shortcut(for: .openSettings, fallback: "⌘,"))
                if items.shortcuts { menuRow("Shortcuts…") }
                if items.undo { menuRow("Undo Last Move", key: shortcut(for: .undo)) }
                if items.checkForUpdates || updates.updateWaiting {
                    menuRow(updates.updateWaiting ? "Update Available…" : "Check for Updates…")
                }
                menuRow("Quit Tessera", key: "⌘Q")
            }
            .font(.caption)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Configured menu")
        }
    }

    private func menuRow(_ title: String, key: String? = nil, submenu: Bool = false) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            if let key { Text(key).monospaced().foregroundStyle(.secondary) }
            if submenu { Image(systemName: "chevron.right").accessibilityLabel("Submenu") }
        }
        .accessibilityElement(children: .combine)
    }

    private func shortcut(for command: Command, fallback: String? = nil) -> String? {
        guard items.shortcutKeys, settings.hotkeysEnabled else { return fallback }
        return settings.hotkeys.first {
            $0.enabled && $0.command == command && $0.hotkey.menuKeyEquivalent != nil
        }?.hotkey.displayString ?? fallback
    }

    private var menuEffect: SettingsEffect {
        let menuState = settings.showMenuBarIcon ? "Visible" : "Hidden"
        if let (shown, purpose) = menuItem {
            return SettingsEffect(summary: purpose,
                facts: [.init("Menu item", settings.showMenuBarIcon
                    ? (shown ? "Shown" : "Hidden") : "Menu hidden")])
        }
        if anchor == "Show each item's shortcut" {
            return SettingsEffect(summary: "Shows assigned keys beside matching menu items while global hotkeys are on.",
                facts: [.init("Shortcut labels", !settings.showMenuBarIcon ? "Menu hidden"
                    : settings.hotkeysEnabled ? SettingsEffect.onOff(items.shortcutKeys) : "Global hotkeys off")])
        }
        if !settings.showMenuBarIcon {
            return SettingsEffect(summary: "Open Tessera from Spotlight or Finder to reach Settings.", facts: [
                .init("Menu bar icon", menuState), .init("Saved icon", settings.menuBarIcon.displayName)
            ])
        }
        return SettingsEffect(summary: "The menu bar icon opens Tessera's controls and window actions.", facts: [
            .init("Icon", settings.menuBarIcon.displayName), .init("Menu bar icon", menuState)
        ])
    }

    private var menuItem: (Bool, String)? {
        switch anchor {
        case "Status line (how to snap)":
            (items.statusLine, "The status line shows the trigger keys. During setup it shows the missing Accessibility permission.")
        case "What Just Happened?":
            (items.explain, "Opens the coach for the most recent action.")
        case "Snap Front Window submenu":
            (items.snapSubmenu, "Opens the layouts and tiling actions for the front window.")
        case "Columns submenu":
            (items.columnsSubmenu, "Shows available counts for the front window's display.")
        case "Shortcuts…":
            (items.shortcuts, "Opens the Shortcuts pane to edit global hotkeys.")
        case "Undo Last Move":
            (items.undo, "Returns the last window Tessera moved to its previous placement.")
        case "Check for Updates…":
            (items.checkForUpdates || updates.updateWaiting, "Checks for an update or opens a waiting update. A waiting update can show this entry independently.")
        default: nil
        }
    }
}

struct SettingsAutomationEffect: View {
    let anchor: String?
    let urlEnabled: Bool
    let saveError: String?
    let isReplacing: Bool
    let cliInstalled: Bool

    var body: some View {
        switch anchor {
        case "Install Command-Line Tool":
            SettingsEffect(summary: "Links Tessera's bundled command to ~/.local/bin/tessera. Add ~/.local/bin to PATH to run it as tessera.",
                facts: [.init("Command-line link", cliInstalled ? "Installed for this copy" : "Install available")])
        case "Export settings…":
            SettingsEffect(summary: "Writes a copy of your current settings to a JSON file you choose.",
                facts: [.init("File contents", "Tessera preferences, shortcuts, themes and learned splits")])
        case "Import settings…":
            SettingsEffect(summary: "Checks a settings JSON file, backs up the current settings and replaces them.",
                facts: [.init("Import", isReplacing ? "In progress" : saveError == nil ? "Waiting for a file" : "A settings save issue needs attention")])
        default:
            SettingsEffect(summary: urlEnabled
                ? "Other apps and websites can open tessera:// links to run supported Tessera actions."
                : "Tessera ignores action links from other apps and websites.",
                facts: [.init("URL automation", SettingsEffect.onOff(urlEnabled))])
        }
    }
}

struct SettingsUpdatesEffect: View {
    let settings: UpdateSettings
    let anchor: String?
    @ObservedObject private var service = UpdateService.shared

    var body: some View {
        switch anchor {
        case "Last checked":
            SettingsEffect(summary: "The date and time Sparkle last checked for a new Tessera release.",
                facts: [.init("Last checked", service.lastUpdateCheckDate?.formatted(date: .abbreviated, time: .shortened) ?? "Never")])
        case "Check Now":
            SettingsEffect(summary: "Checks GitHub for the latest eligible version and shows any update.",
                facts: [.init("Manual check", availability), .init("Versions", channel)])
        case "Check for updates automatically":
            SettingsEffect(summary: "Sparkle can look for new releases in the background.",
                facts: [.init("Automatic checks", SettingsEffect.onOff(settings.checkAutomatically)), .init("Versions", channel)])
        case "Frequency":
            SettingsEffect(summary: "Sets how often Sparkle checks for updates.",
                facts: [.init("Schedule", settings.checkAutomatically ? settings.interval.displayName
                    : "\(settings.interval.displayName) · Automatic checks off")])
        case "Download and install automatically":
            SettingsEffect(summary: "Sparkle downloads and installs verified updates when automatic checks and installs are both on.",
                facts: [.init("Automatic installation", settings.checkAutomatically
                    ? SettingsEffect.onOff(settings.installAutomatically) : "Automatic checks off")])
        case "Include beta versions":
            SettingsEffect(summary: UpdatesPane.alwaysBeta ? "Beta builds always receive beta updates."
                : "Beta builds become eligible in addition to stable releases.",
                facts: [.init("Versions", channel)])
        case "Restore Defaults":
            SettingsEffect(summary: "Restores weekly checks and asks before installing.",
                facts: [.init("Versions", UpdatesPane.alwaysBeta ? "Stable and beta" : "Stable")])
        default:
            SettingsEffect(summary: "Sparkle checks GitHub for Tessera releases and verifies each update before installing.",
                facts: [.init("Checks", settings.checkAutomatically ? settings.interval.displayName : "Manual"), .init("Versions", channel)])
        }
    }

    private var channel: String { settings.includeBetas || UpdatesPane.alwaysBeta ? "Stable and beta" : "Stable" }

    private var availability: String {
        if service.replacedSinceLaunch { return "Reopen Tessera first" }
        if service.updateWaiting { return "An update is waiting" }
        return service.canCheckForUpdates ? "Ready" : "Currently unavailable"
    }
}

struct SettingsAboutEffect: View {
    private var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "Unknown"
        return (info["CFBundleVersion"] as? String).map { "\(version) (\($0))" } ?? version
    }

    var body: some View {
        SettingsEffect(summary: "Copy version puts the app version and build number on your clipboard.",
            facts: [.init("Version", version), .init("Licence", "GPL-3.0"), .init("Requires", "macOS 15 or later")])
    }
}
