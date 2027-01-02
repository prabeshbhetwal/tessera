import SwiftUI
import TesseraCore

/// Ring feedback, window movement after a snap, preview transitions, messages, tips and spoken feedback.
struct MotionPane: View {
    @Bindable var model: SettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.settingsInspector) private var navigation
    @Environment(\.settingsHighlight) private var highlight
    @FocusState private var focusedControl: String?
    @State private var customDurationExpanded = false

    var body: some View {
        let p = $model.settings.preview
        let s = model.settings.preview
        let seconds = model.settings.snapSeconds
        Form {
            if reduceMotion {
                Section {
                    Callout(.info, "Reduce Motion is on in System Settings. The Ring, window previews and snapped windows change position immediately.")
                }
            }

            Section {
                Toggle("Animate Ring selection", isOn: $model.settings.ring.selectionMotionEnabled)
                    .focused($focusedControl, equals: "Animate Ring selection")
                    .settingAnchor("Animate Ring selection")
            } header: {
                InfoHeader("Ring selection", info: "A marker follows your direction around the Ring and neighbouring layouts lift briefly. Reduce Motion uses a stationary marker.")
            }

            Section {
                Picker("Speed", selection: Binding(
                    get: { SnapSpeed(seconds: seconds) },
                    set: { if let speed = $0 { model.settings.snapSeconds = speed.seconds } }
                )) {
                    if SnapSpeed(seconds: seconds) == nil { Text("Custom").tag(SnapSpeed?.none) }
                    ForEach(SnapSpeed.allCases, id: \.self) { Text($0.displayName).tag(Optional($0)) }
                }
                .pickerStyle(.menu)
                .focused($focusedControl, equals: "Speed")
                .settingAnchor("Speed")

                DisclosureGroup(isExpanded: $customDurationExpanded) {
                    SliderRow(title: "Duration", value: $model.settings.snapSeconds, range: 0...SnapSpeed.maxSeconds,
                              step: 0.01, format: { $0 == 0 ? "Instant" : String(format: "%.2f s", $0) }, focus: $focusedControl)
                    if SnapSpeed(seconds: seconds) == nil {
                        Caption("Custom speed. Pick a preset to go back to a set speed.")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } label: {
                    HStack {
                        Text("Custom duration")
                        Spacer()
                        Text(seconds == 0 ? "Instant" : String(format: "%.2f s", seconds))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            } header: {
                InfoHeader("Snap speed", info: "How long a window takes to glide into place, for the Ring and shortcuts alike. Instant jumps straight there.")
            }

            Section {
                Toggle("Animate the preview between selections", isOn: p.morph)
                    .focused($focusedControl, equals: "Animate the preview between selections")
                    .settingAnchor("Animate the preview between selections")
                if s.morph || highlight == "motion/Transition speed" {
                    SliderRow(title: "Transition duration", value: p.springResponse, range: 0...SettingsGeometryLimits.maxSpringResponse,
                              step: 0.01, format: { $0 == 0 ? "Instant" : SliderRow.seconds($0) }, anchor: "Transition speed", focus: $focusedControl)
                        .disabled(!s.morph)
                }
            } header: {
                InfoHeader("Preview transition", info: "The preview glides smoothly between selections. A shorter duration is faster. At zero, the preview changes instantly even when animation is enabled.")
            }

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
                InfoHeader("Messages", info: "Short notes such as “5 columns” confirm what a shortcut did.")
            }

            HelpSection(model: model)

            Section("Spoken feedback") {
                Toggle("Announce the selection with VoiceOver", isOn: $model.settings.announceSelection)
                    .settingAnchor("Announce the selection with VoiceOver")
            }

            ResetSection(keeps: "Keeps your tip history.",
                         changes: "The preview transition will use the saved animation and duration from “\(model.settings.themeName)”. You’ll also lose your choices for Ring animation, snap speed, messages, tips and spoken feedback.") {
                var next = model.settings
                next.ring.selectionMotion = nil
                next.snapSeconds = TesseraSettings.defaults.snapSeconds
                let theme = next.selectedTheme.preview
                next.preview.morph = theme.morph
                next.preview.springResponse = theme.springResponse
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
        .onChange(of: focusedControl) { _, anchor in
            if let anchor { navigation?.inspect(anchor == "Transition duration" ? "Transition speed" : anchor, in: "motion") }
        }
        .onAppear {
            if SnapSpeed(seconds: model.settings.snapSeconds) == nil { customDurationExpanded = true }
        }
        .onChange(of: highlight, initial: true) { _, id in
            if id == "motion/Duration" { customDurationExpanded = true }
        }
    }
}

#Preview {
    MotionPane(model: SettingsModel())
}
