import SwiftUI
import TesseraCore

/// The larger interactive demonstrations from beta.34, available from the live preview.
struct SettingsExpandedDemo: View {
    let model: SettingsModel
    let navigation: SettingsNavigation
    let displays: [DisplayContext]
    @State private var interactive = false
    @State private var cues: DemoCueState
    @Environment(\.dismiss) private var dismiss

    init(model: SettingsModel, navigation: SettingsNavigation, displays: [DisplayContext]) {
        self.model = model
        self.navigation = navigation
        self.displays = displays
        let state = DemoCueState()
        state.cue = Self.initialCue(for: navigation)
        state.apply = { [model] change in change(&model.settings) }
        _cues = State(initialValue: state)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(navigation.pane.title) demo").font(.headline)
                Spacer()
                if [.ring, .splits, .displays, .overlay].contains(navigation.pane) {
                    Button(interactive ? "Back to Preview" : "Interactive Demo") { interactive.toggle() }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(14)
            Divider()
            if interactive || navigation.pane == .shortcuts {
                SettingsDemo(pane: navigation.pane, settings: model.settings)
                    .environment(cues)
                    .frame(height: 490)
            } else if navigation.pane == .cycles {
                CyclesDemo(settings: model.settings, selectedName: navigation.cycleName,
                           displays: displays, artworkHeight: 180)
                    .padding()
                    .frame(minWidth: 300, idealWidth: 440)
            } else if navigation.pane == .displays {
                ScrollView {
                    SettingsDisplaysEffect(settings: model.settings, anchor: navigation.inspectedEntry?.anchor,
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
            } else if navigation.pane == .splits {
                ScrollView {
                    SettingsSplitsEffect(settings: model.settings, anchor: navigation.inspectedEntry?.anchor, displays: displays, expanded: true)
                        .padding(16)
                }
                .frame(minWidth: 360, idealWidth: 460, maxHeight: 420)
            } else {
                ScrollView {
                    VisualSettingsPreview(settings: model.settings, pane: navigation.pane, entry: navigation.inspectedEntry,
                                          direction: navigation.ringIndex, compact: false, expanded: true)
                        .padding(16)
                }
                .frame(minWidth: 360, idealWidth: 460, maxHeight: 440)
            }
        }
        .onAppear {
            cues.cue = Self.initialCue(for: navigation)
            cues.apply = { [model] change in change(&model.settings) }
        }
    }

    private static func initialCue(for navigation: SettingsNavigation) -> DemoCue? {
        switch navigation.pane {
        case .ring:
            switch navigation.inspectedEntry?.anchor {
            case "Radius": .ringSize("Radius")
            case "Thickness": .ringSize("Thickness")
            case "Point threshold": .flickDistance
            case "Pointing: slow down to pick a column": .pointing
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
