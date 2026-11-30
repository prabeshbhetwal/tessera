import SwiftUI
import TesseraCore

/// Window appearance, Ring styling, saved themes and overlay colours.
/// A theme is a snapshot of the colours and preview settings; picking one applies them together.
struct OverlayPane: View {
    @Bindable var model: SettingsModel
    @State private var newThemeName = ""

    /// Name of the theme that takes edits made to a built-in theme.
    private static let editedName = SettingsModel.editedThemeName

    private var theme: Theme { model.settings.selectedTheme }
    private var customIndex: Int? { model.customThemeIndex }
    private var trimmedName: String { newThemeName.trimmingCharacters(in: .whitespaces) }
    private var nameTakenByBuiltIn: Bool { Theme.builtIn.contains { $0.name == trimmedName } }
    /// "Custom" is where colour edits to a built-in theme land, overwriting it each time.
    private var nameReserved: Bool { trimmedName == Self.editedName }
    private var canSave: Bool { !(trimmedName.isEmpty || nameTakenByBuiltIn || nameReserved) }

    @State private var deletingTheme = false

    var body: some View {
        Form {
            Section("Tessera windows") {
                AppearancePicker(selection: $model.settings.appearance)
                    .settingAnchor("Appearance")
                Button("Show on Screen") {
                    NotificationCenter.default.post(name: .tesseraPreviewOverlay, object: nil)
                }
                .help("Shows the ring on screen for three seconds. No window moves.")
                .settingAnchor("Show on Screen")
            }

            Section {
                // Re-picking the current theme must not throw away preview changes made since it was picked.
                Picker("Theme", selection: Binding.choice(model.settings.themeName) { name in
                    model.settings.themeName = name
                    applyPreview(of: model.settings.selectedTheme)
                }) {
                    ForEach(model.settings.allThemes, id: \.name) { Text($0.name).tag($0.name) }
                }
                .settingAnchor("Theme")
                HStack {
                    TextField("Save the current look as", text: $newThemeName, prompt: Text("Theme name"))
                        .onSubmit { if canSave { saveTheme() } }
                    Button("Save Theme") { saveTheme() }
                        .disabled(!canSave)
                }
                .settingAnchor("Save theme")
                if nameTakenByBuiltIn {
                    Caption("\(trimmedName) is a built-in theme. Pick another name.")
                } else if nameReserved {
                    Caption("\u{201C}\(trimmedName)\u{201D} holds your unsaved colour changes. Pick another name.")
                } else if model.settings.customThemes.contains(where: { $0.name == trimmedName }) {
                    Caption("Saving replaces the theme named \(trimmedName).")
                }
                if let customIndex {
                    HStack {
                        Spacer()
                        Button("Delete \u{201C}\(model.settings.customThemes[customIndex].name)\u{201D}", role: .destructive) {
                            deletingTheme = true
                        }
                        .confirmationDialog("Delete this saved theme?", isPresented: $deletingTheme, titleVisibility: .visible) {
                            Button("Delete Theme", role: .destructive) {
                                guard model.settings.customThemes.indices.contains(customIndex) else { return }
                                model.settings.customThemes.remove(at: customIndex)
                                model.settings.themeName = Theme.default.name
                                applyPreview(of: .default)
                            }
                        }
                    }
                }
            } header: {
                InfoHeader("Theme", info: "A theme saves these colours and your Window Preview settings. "
                    + (customIndex == nil
                        ? "Built-in themes never change: when you change a colour, Tessera saves it as \u{201C}\(Self.editedName)\u{201D}."
                        : "Changes save to \u{201C}\(theme.name)\u{201D} as you make them."))
            }

            RingLookSections(model: model)

            Section {
                ColorPicker("Ring", selection: colorBinding(\.ring.fillHex), supportsOpacity: false).settingAnchor("Ring")
                SliderRow(title: "Ring tint", value: Binding(
                    get: { theme.ring.opacity }, set: { v in edit { $0.ring.opacity = v } }
                ), range: 0...1, step: 0.05, format: SliderRow.percent)
                ColorPicker("Lines and icons", selection: colorBinding(\.ring.strokeHex), supportsOpacity: false).settingAnchor("Lines and icons")
                ColorPicker("Selected layout", selection: colorBinding(\.accentHex), supportsOpacity: false).settingAnchor("Selected layout")
                ColorPicker("Grid", selection: colorBinding(\.ring.gridHex), supportsOpacity: false).settingAnchor("Grid")
            } header: {
                Text("Ring colours")
            }

            Section {
                ColorPicker("Snap preview", selection: colorBinding(\.previewHex), supportsOpacity: false).settingAnchor("Snap preview")
                ColorPicker("Label", selection: colorBinding(\.labelHex), supportsOpacity: false).settingAnchor("Label")
                ColorPicker("Label text", selection: colorBinding(\.labelTextHex), supportsOpacity: false).settingAnchor("Label text")
                ColorPicker("Outline of the current frame", selection: colorBinding(\.outlineHex), supportsOpacity: false).settingAnchor("Outline of the current frame")
                ColorPicker("Dimming", selection: colorBinding(\.dimHex), supportsOpacity: false).settingAnchor("Dimming")
            } header: {
                Text("Preview and label colours")
            }

            ResetSection(keeps: "Keeps your saved themes and preview settings.") {
                var next = model.settings
                next.appearance = .system
                next.themeName = Theme.default.name
                next.ring.takeLook(from: .default)
                model.settings = next
            }
        }
        .formStyle(.grouped)
    }

    /// Applies the selected theme's preview styling while preserving the user's Motion preferences.
    private func applyPreview(of theme: Theme) {
        var preview = theme.preview
        preview.morph = model.settings.preview.morph
        preview.springResponse = model.settings.preview.springResponse
        model.settings.preview = preview
    }

    /// Applies a change to the selected custom theme, forking a built-in one into "Custom" first.
    private func edit(_ change: (inout Theme) -> Void) { model.editTheme(change) }

    private func colorBinding(_ field: WritableKeyPath<Theme, String>) -> Binding<Color> { model.themeColor(field) }

    private func saveTheme() {
        let base = theme
        var saved = base
        saved.name = trimmedName
        saved.preview = model.settings.preview
        model.settings.customThemes.removeAll { $0.name == saved.name }
        model.settings.customThemes.append(saved)
        model.settings.themeName = saved.name
        newThemeName = ""
    }
}

#Preview {
    OverlayPane(model: SettingsModel())
}
