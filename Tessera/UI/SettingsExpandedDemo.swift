import SwiftUI

/// The larger interactive demonstrations from beta.34, available from the live preview.
struct SettingsExpandedDemo: View {
    let model: SettingsModel
    let navigation: SettingsNavigation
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
            if navigation.pane == .motion {
                MotionDemo(settings: model.settings, entry: navigation.inspectedEntry,
                           direction: navigation.ringIndex, artworkHeight: 240)
                    .padding()
                    .frame(minWidth: 300, idealWidth: 440)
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
