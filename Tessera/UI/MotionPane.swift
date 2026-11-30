import SwiftUI
import TesseraCore

/// Ring feedback, window movement after a snap, and preview transitions.
struct MotionPane: View {
    @Bindable var model: SettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.settingsInspector) private var navigation
    @FocusState private var focusedControl: String?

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
                    ForEach(SnapSpeed.allCases, id: \.self) { Text($0.displayName).tag(Optional($0)) }
                }
                .pickerStyle(.segmented)
                .focused($focusedControl, equals: "Speed")
                .settingAnchor("Speed")
                SliderRow(title: "Duration", value: $model.settings.snapSeconds, range: 0...SnapSpeed.maxSeconds,
                          step: 0.01, format: { $0 == 0 ? "Instant" : String(format: "%.2f s", $0) }, focus: $focusedControl)
                if SnapSpeed(seconds: seconds) == nil { Caption("Custom speed. Pick a preset to go back to a set speed.") }
            } header: {
                InfoHeader("Snap speed", info: "How long a window takes to glide into place, for the ring and shortcuts alike. Instant jumps straight there.")
            }

            Section {
                Toggle("Animate the preview between selections", isOn: p.morph)
                    .focused($focusedControl, equals: "Animate the preview between selections")
                    .settingAnchor("Animate the preview between selections")
                SliderRow(title: "Spring response", value: p.springResponse, range: 0...SettingsGeometryLimits.maxSpringResponse,
                          step: 0.01, format: SliderRow.seconds, focus: $focusedControl)
                    .disabled(!s.morph)
                if !s.morph { Caption("Turn on the morph to adjust it.") }
            } header: {
                InfoHeader("Preview morph", info: "The preview glides between selections. Lower Spring response is snappier; 0 turns the animation off.")
            }

            ResetSection {
                var next = model.settings
                next.ring.selectionMotion = nil
                next.snapSeconds = TesseraSettings.defaults.snapSeconds
                let theme = next.selectedTheme.preview
                next.preview.morph = theme.morph
                next.preview.springResponse = theme.springResponse
                model.settings = next
            }
        }
        .formStyle(.grouped)
        .onChange(of: focusedControl) { _, anchor in
            if let anchor { navigation?.inspect(anchor, in: "motion") }
        }
    }
}

#Preview {
    MotionPane(model: SettingsModel())
}
