import SwiftUI
import TesseraCore

/// The larger interactive demonstrations from beta.34, available from the live preview.
struct SettingsExpandedDemo: View {
    let model: SettingsModel
    let navigation: SettingsNavigation
    let displays: [DisplayContext]
    @State private var cues = DemoCueState()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(navigation.pane.title) demo").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(14)
            Divider()
            if navigation.pane == .cycles {
                CyclesDemo(settings: model.settings, selectedName: navigation.cycleName,
                           displays: displays, artworkHeight: 180)
                    .padding()
                    .frame(minWidth: 300, idealWidth: 440)
            } else if navigation.pane == .displays, let anchor = navigation.inspectedEntry?.anchor {
                ScrollView {
                    SettingsDisplaysEffect(settings: model.settings, anchor: anchor,
                                           selectedKey: navigation.displayKey, displays: displays)
                        .environment(\.settingsInspector, navigation)
                        .padding()
                }
                .frame(idealWidth: 440, idealHeight: 380)
            } else if navigation.pane == .motion {
                if let anchor = navigation.inspectedEntry?.anchor, SettingsPane.feedbackAnchors.contains(anchor) {
                    SettingsFeedbackEffect(settings: model.settings, anchor: anchor)
                        .padding()
                        .frame(minWidth: 300, idealWidth: 440)
                } else {
                    MotionDemo(settings: model.settings, entry: navigation.inspectedEntry,
                               direction: navigation.ringIndex, artworkHeight: 240)
                        .padding()
                        .frame(minWidth: 300, idealWidth: 440)
                }
            } else if navigation.pane == .splits, let anchor = navigation.inspectedEntry?.anchor,
                      anchor != "Resize neighbours to fill the display", anchor != "Fill the space when a window closes" {
                ScrollView {
                    SettingsSplitsEffect(settings: model.settings, anchor: anchor, displays: displays, expanded: true)
                        .padding(16)
                }
                .frame(minWidth: 360, idealWidth: 460, maxHeight: 420)
            } else if usesGuidedVisual {
                ScrollView {
                    VisualSettingsPreview(settings: model.settings, pane: navigation.pane, entry: navigation.inspectedEntry,
                                          direction: navigation.ringIndex, compact: false, expanded: true)
                        .padding(16)
                }
                .frame(minWidth: 360, idealWidth: 460, maxHeight: 440)
            } else {
                SettingsDemo(pane: navigation.pane, settings: model.settings)
                    .environment(cues)
                    .frame(height: 490)
            }
        }
        .onAppear {
            cues.cue = initialCue
            cues.apply = { [model] change in change(&model.settings) }
        }
    }

    private var usesGuidedVisual: Bool {
        guard let anchor = navigation.inspectedEntry?.anchor, navigation.pane.previews(anchor) else { return false }
        switch navigation.pane {
        case .overlay: return true
        case .ring:
            return [
                "Pointing: a longer move picks a column of the grid",
                "Click while pointing to span several columns",
                "Press and release without moving to tile all windows",
                "Navigate the open ring with the keyboard",
                "Top band",
                "Bottom band",
            ].contains(anchor)
        default: return false
        }
    }

    private var initialCue: DemoCue? {
        switch navigation.pane {
        case .ring:
            switch navigation.inspectedEntry?.anchor {
            case "Radius": .ringSize("Radius")
            case "Thickness": .ringSize("Thickness")
            case "Point threshold": .flickDistance
            case "Pointing: a longer move picks a column of the grid": .pointing
            case "Press and release without moving to tile all windows": .tapTiles
            default: .wedge(navigation.ringIndex)
            }
        case .shortcuts: navigation.hotkeyID.map(DemoCue.hotkey)
        case .cycles: navigation.cycleName.map(DemoCue.cycle)
        case .splits:
            switch navigation.inspectedEntry?.anchor {
            case "Resize neighbours to fill the display": .reflow
            case "Fill the space when a window closes": .fillGap
            default: nil
            }
        default: nil
        }
    }
}
