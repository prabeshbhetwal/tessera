import SwiftUI
import TesseraCore

struct PreviewPane: View {
    @Bindable var model: SettingsModel
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.settingsHighlight) private var highlight
    @State private var screenCaptureAllowed = Permissions.isScreenCaptureAllowed
    private var customIndex: Int? { model.customThemeIndex }

    var body: some View {
        let s = model.settings.preview
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Fill the preview with")
                    ViewThatFits(in: .horizontal) {
                        PreviewStylePicker(selection: preview(\.style), theme: model.settings.activeTheme)
                            .fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(PreviewStyle.allCases, id: \.self) { style in
                                Button {
                                    preview(\.style).wrappedValue = style
                                } label: {
                                    Label(style.displayName, systemImage: s.style == style ? "checkmark.circle.fill" : "circle")
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(s.style == style ? .isSelected : [])
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .settingAnchor("Fill the preview with")
                if s.style == .snapshot, !screenCaptureAllowed {
                    Callout(.warning, "Needs Screen Recording permission. Until then the preview stays a tinted box.") {
                        Button("Grant Screen Recording…") {
                            Permissions.requestScreenCapture()
                            screenCaptureAllowed = Permissions.isScreenCaptureAllowed
                        }
                    }
                    .settingAnchor("Screen Recording")
                } else if highlight == "preview/Screen Recording" {
                    Callout(.info, screenCaptureAllowed ? "Screen Recording access granted." : "Only Window snapshot needs Screen Recording. Select it to grant access.")
                        .settingAnchor("Screen Recording")
                }
                SliderRow(title: "Fill opacity", value: preview(\.opacity), range: 0...1, step: 0.05, format: SliderRow.percent)
                SliderRow(title: "Border width", value: preview(\.borderWidth), range: 0...10, step: 0.5)
                Toggle("Match the window’s corner radius", isOn: preview(\.useWindowCornerRadius)).settingAnchor("Match the window's corner radius")
                SliderRow(title: "Corner radius", value: preview(\.cornerRadius), range: 0...30)
                    .disabled(s.useWindowCornerRadius)
            } header: {
                InfoHeader("Preview", info: Self.caption(for: s.style))
            }

            Section("Label") {
                Toggle("Show a label on the preview", isOn: preview(\.showLabel)).settingAnchor("Show a label on the preview")
                Group {
                    Toggle("Size in points", isOn: preview(\.labelShowsSize)).settingAnchor("Size in points")
                    Toggle("Slot name", isOn: preview(\.labelShowsSlot)).settingAnchor("Slot name")
                    Picker("Position", selection: preview(\.labelPosition)) {
                        Text("Centre").tag(LabelPosition.center)
                        Text("Bottom").tag(LabelPosition.bottom)
                    }
                    .pickerStyle(.segmented)
                    .disabled(!s.labelShowsSize && !s.labelShowsSlot)
                    .settingAnchor("Position")
                }
                .disabled(!s.showLabel)
                if s.showLabel, !s.labelShowsSize, !s.labelShowsSlot {
                    Caption("With both parts off, no label is shown.")
                }
            }

            Section("Around the preview") {
                Toggle("Dim the windows the preview covers", isOn: preview(\.showNeighbours)).settingAnchor("Dim the windows the preview covers")
                SliderRow(title: "Dim strength", value: preview(\.dimStrength), range: 0...1, step: 0.05, format: SliderRow.percent)
                    .disabled(!s.showNeighbours && !model.settings.help.dimScreen)
                    .help("Shared by window previews and the background behind tips.")
                Toggle("Outline where the window is now (dashed)", isOn: preview(\.showCurrentOutline)).settingAnchor("Outline where the window is now (dashed)")
                Toggle("Outline where neighbours will move", isOn: preview(\.showNeighbourGoals)).settingAnchor("Outline where neighbours will move")
            }

            ResetSection(keeps: "Keeps your theme colours and motion preferences.",
                         changes: "You’ll lose your preview style, fill, border, corner, label and surrounding-window choices."
                             + (customIndex == nil ? "" : " This also replaces the preview saved in “\(model.settings.themeName)”.")) {
                var next = model.settings
                var preview = PreviewSettings.default
                preview.morph = next.preview.morph
                preview.springResponse = next.preview.springResponse
                next.preview = preview
                if let i = customIndex, next.customThemes.indices.contains(i) {
                    var themePreview = PreviewSettings.default
                    themePreview.morph = next.customThemes[i].preview.morph
                    themePreview.springResponse = next.customThemes[i].preview.springResponse
                    next.customThemes[i].preview = themePreview
                }
                model.settings = next
            }
        }
        .formStyle(.grouped)
        .onChange(of: appearsActive) { _, active in
            if active { screenCaptureAllowed = Permissions.isScreenCaptureAllowed }
        }
        .onAppear { screenCaptureAllowed = Permissions.isScreenCaptureAllowed }
    }

    private static func caption(for style: PreviewStyle) -> String {
        switch style {
        case .tint: "A box in the preview colour. Appears instantly and looks the same every time."
        case .snapshot: "The box appears first, then a picture of the window fades in, scaled to fit."
        case .appIcon: "The box with the moving app’s icon in the middle."
        }
    }

    /// Preview settings are what the overlay uses right now. A selected custom theme keeps them in step;
    /// a built-in theme is never changed by them (they are captured by "Save as Theme").
    private func preview<T>(_ field: WritableKeyPath<PreviewSettings, T>) -> Binding<T> {
        Binding(
            get: { model.settings.preview[keyPath: field] },
            set: { value in
                var next = model.settings
                next.preview[keyPath: field] = value
                if let i = customIndex, next.customThemes.indices.contains(i) {
                    next.customThemes[i].preview[keyPath: field] = value
                }
                model.settings = next
            }
        )
    }

}
