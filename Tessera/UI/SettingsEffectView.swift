import SwiftUI
import TesseraCore

/// Read-only examples and current values for settings that do not use an overlay preview.
struct SettingsEffectView: View {
    let model: SettingsModel
    let pane: SettingsPane
    let entry: SettingsEntry?
    let displays: [DisplayContext]

    @Environment(\.settingsInspector) private var navigation
    var playbackEnabled = true

    private var anchor: String? { entry?.pane == pane.key ? entry?.anchor : nil }

    var body: some View {
        let settings = model.settings
        switch pane {
        case .cycles:
            CyclesDemo(settings: settings, selectedName: navigation?.cycleName, displays: displays)
        case .displays:
            SettingsDisplaysEffect(settings: settings, anchor: anchor, selectedKey: navigation?.displayKey, displays: displays)
        case .splits:
            SettingsSplitsEffect(settings: settings, anchor: anchor, displays: displays)
        case .general, .automation, .shortcuts, .excludedApps, .updates, .about, .ring, .overlay, .preview, .motion:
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

extension View {
    func settingsSampleSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        return background(.quinary, in: shape)
            .overlay { shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.65)).allowsHitTesting(false) }
    }
}

struct SettingsEffectCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) { content }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .settingsSampleSurface()
    }
}
