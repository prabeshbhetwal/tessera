import SwiftUI
import TesseraCore

/// Controls for the Tips section in Motion & Feedback.
struct HelpSection: View {
    @Bindable var model: SettingsModel
    @Environment(\.settingsHighlight) private var highlight
    /// Set by Show Tips Again; the confirmation stays until the pane is left.
    @State private var tipsReset = false

    var body: some View {
        let hasSeen = !model.settings.help.seenMoments.isEmpty
        Section {
            Toggle("Show tips on their own", isOn: $model.settings.help.autoShow).settingAnchor("Show tips on their own")
            Toggle("Dim the screen behind tips", isOn: $model.settings.help.dimScreen).settingAnchor("Dim the screen behind tips")
            if hasSeen || tipsReset || highlight == "motion/Show Tips Again" {
                HStack {
                    Button("Show Tips Again") {
                        model.settings.help.seenMoments = []
                        tipsReset = true
                    }
                    .disabled(!hasSeen)
                    .settingAnchor("Show Tips Again")
                    if tipsReset { Caption("Tips will show again.") }
                    else if !hasSeen { Caption("No tips have been shown yet.") }
                    Spacer()
                }
                .onDisappear { tipsReset = false }
            }
        } header: {
            InfoHeader("Tips", info: "What Just Happened? in the menu bar explains the last thing Tessera did. Choose the dimming colour in Appearance. Dim strength in Window Preview also controls the background behind tips.")
        }
    }
}
