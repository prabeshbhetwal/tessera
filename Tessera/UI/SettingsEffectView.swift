import SwiftUI
import TesseraCore

/// Read-only examples and current values for settings that do not use an overlay preview.
struct SettingsEffectView: View {
    let model: SettingsModel
    let pane: SettingsPane
    let entry: SettingsEntry?
    let displays: [DisplayContext]

    @Environment(\.settingsInspector) private var navigation
    @AppStorage(AppDelegate.urlAutomationEnabledKey) private var urlAutomationEnabled = false

    private var anchor: String? { entry?.pane == pane.key ? entry?.anchor : nil }

    var body: some View {
        let settings = model.settings
        switch pane {
        case .general:
            SettingsGeneralEffect(settings: settings, anchor: anchor)
        case .automation:
            SettingsAutomationEffect(
                anchor: anchor, urlEnabled: urlAutomationEnabled, saveError: model.saveError,
                isReplacing: model.isReplacingSettings, cliInstalled: navigation?.commandLineInstalled ?? CLIInstaller.isInstalled
            )
        case .shortcuts:
            SettingsShortcutsEffect(settings: settings, anchor: anchor, selectedID: navigation?.hotkeyID)
        case .cycles:
            SettingsCyclesEffect(
                settings: settings, anchor: anchor, selectedName: navigation?.cycleName, displays: displays
            )
        case .displays:
            SettingsDisplaysEffect(settings: settings, anchor: anchor, selectedKey: navigation?.displayKey, displays: displays)
        case .splits:
            SettingsSplitsEffect(settings: settings, anchor: anchor, displays: displays)
        case .excludedApps:
            SettingsExclusionsEffect(bundleIDs: settings.excludedBundleIDs, anchor: anchor)
        case .feedback:
            SettingsFeedbackEffect(settings: settings, anchor: anchor)
        case .updates:
            SettingsUpdatesEffect(settings: settings.updates, anchor: anchor)
        case .about:
            SettingsAboutEffect()
        case .ring, .overlay, .preview, .motion:
            EmptyView()
        }
    }
}

struct SettingsEffect: View {
    let summary: String
    var facts: [Fact] = []

    struct Fact {
        let title: String
        let value: String

        init(_ title: String, _ value: String) {
            self.title = title
            self.value = value
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(summary)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(facts, id: \.title) { fact in
                VStack(alignment: .leading, spacing: 2) {
                    Text(fact.title).font(.caption).foregroundStyle(.secondary)
                    Text(fact.value)
                        .font(.callout.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func onOff(_ value: Bool) -> String { value ? "On" : "Off" }

    static func number(_ value: Double, unit: String) -> String {
        guard value.isFinite else { return "Unavailable" }
        return value.formatted(.number.precision(.fractionLength(0...1))) + " " + unit
    }

    static func count(_ value: Int, one: String, many: String) -> String {
        "\(value.formatted()) \(value == 1 ? one : many)"
    }

    static func displayName(_ display: DisplayContext) -> String {
        let centre = CGPoint(x: display.visibleFrame.midX, y: display.visibleFrame.midY)
        return NSScreen.screens.first { $0.frame.contains(centre) }?.localizedName ?? "Display"
    }
}

struct SettingsEffectCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary) }
    }
}
