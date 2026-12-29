import SwiftUI
import TesseraCore

/// Live Preview for Named layouts and Restore My Desk.
extension SettingsSplitsEffect {
    private static let messy = [CGRect(x: 330, y: 60, width: 470, height: 330), CGRect(x: 90, y: 190, width: 520, height: 320),
                                CGRect(x: 430, y: 240, width: 500, height: 290)]
    private static let desk = [CGRect(x: 30, y: 30, width: 560, height: 510), CGRect(x: 610, y: 295, width: 360, height: 245),
                               CGRect(x: 610, y: 30, width: 360, height: 245)]

    @ViewBuilder var layoutSample: some View {
        if let layout = settings.namedLayouts.last, let key = layout.places.first?.display {
            let display = displays.first { $0.id.storageKey == key } ?? Self.display
            // Front-most is first in the layout and drawn last here.
            let places = layout.places.filter { $0.display == key }.reversed()
            SettingsEffectCard {
                VStack(alignment: .leading, spacing: 4) {
                    SplitPreviewDiagram(screen: display.visibleFrame, windows: places.map { $0.frame(on: display) }, labels: [])
                        .frame(height: expanded ? 180 : 95)
                    Text("Your newest layout · \(layout.name)").font(.caption).foregroundStyle(.secondary)
                }
            }
        } else { deskComparison }
    }

    var deskComparison: some View {
        comparison("Moved around", Self.messy, ["A", "B", "C"], "Back in place", Self.desk, ["A", "B", "C"])
    }

    var layoutEffect: SettingsEffect {
        switch anchor {
        case "Named layouts":
            SettingsEffect(summary: "Applying a layout moves the windows that are open to their saved places. Other windows stay where they are.",
                facts: [.init("Layouts", settings.namedLayouts.count.formatted())])
        case "Remember where windows settle":
            SettingsEffect(summary: settings.remembersDesk
                ? "Windows count as settled once they have stayed put for about ten minutes. Nothing moves until you choose Restore My Desk."
                : "Tessera has stopped remembering. Restore My Desk can still use what it remembered earlier.",
                facts: [.init("Remembering", SettingsEffect.onOff(settings.remembersDesk))])
        default:
            SettingsEffect(summary: "Puts windows back where they last settled on these displays. A window Tessera isn’t sure of stays where it is.")
        }
    }
}
