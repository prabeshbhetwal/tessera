import SwiftUI
import TesseraCore

struct FeedbackPane: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Toggle("Show messages", isOn: $model.settings.showHUD).settingAnchor("Show messages")
                Group {
                    Picker("Position", selection: $model.settings.hudPosition) {
                        ForEach(HUDPosition.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .settingAnchor("Position")
                    SliderRow(title: "Stays for", value: $model.settings.hudSeconds, range: 0.5...5, step: 0.1,
                              format: { String(format: "%.1f s", $0) })
                }
                .disabled(!model.settings.showHUD)
                Button("Preview Shortcut") {
                    NotificationCenter.default.post(name: .tesseraPreviewOverlay, object: nil, userInfo: ["shortcut": true])
                }
                .disabled(!model.settings.showHUD)
                .settingAnchor("Preview Shortcut")
            } header: {
                InfoHeader("Messages", info: "Short notes such as \u{201C}5 columns\u{201D} confirm what a shortcut did.")
            }

            HelpSection(model: model)

            Section("Spoken feedback") {
                Toggle("Announce the selection with VoiceOver", isOn: $model.settings.announceSelection)
                    .settingAnchor("Announce the selection with VoiceOver")
            }

            ResetSection(keeps: "Keeps your tip history.") {
                var next = model.settings
                next.showHUD = true
                next.hudPosition = .bottom
                next.hudSeconds = TesseraSettings.defaults.hudSeconds
                next.announceSelection = true
                next.help.autoShow = true
                next.help.dimScreen = true
                model.settings = next
            }
        }
        .formStyle(.grouped)
    }
}
