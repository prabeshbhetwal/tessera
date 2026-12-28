import SwiftUI
import TesseraCore

/// Window appearance, Ring styling, saved themes and overlay colours.
/// A theme is a snapshot of the colours and preview settings; picking one applies them together.
struct OverlayPane: View {
    @Bindable var model: SettingsModel
    @Environment(\.settingsHighlight) private var highlight
    @State private var savingTheme = false
    @State private var deletingTheme = false
    @State private var coloursExpanded = false

    /// Name of the theme that takes edits made to a built-in theme.
    private static let editedName = SettingsModel.editedThemeName

    private static let colourAnchors: Set<String> = [
        "Ring", "Ring tint", "Lines and icons", "Selected layout", "Grid",
        "Snap preview", "Label", "Label text", "Outline of the current frame", "Dimming",
    ]

    private var theme: Theme { model.settings.selectedTheme }
    private var customIndex: Int? { model.customThemeIndex }

    var body: some View {
        Form {
            Section("Tessera windows") {
                AppearancePicker(selection: $model.settings.appearance)
                    .settingAnchor("Appearance")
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
                    Button("Save as Theme…") { savingTheme = true }
                        .settingAnchor("Save theme")
                    Spacer()
                    if let customIndex {
                        Button("Delete “\(model.settings.customThemes[customIndex].name)”…", role: .destructive) {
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

                DisclosureGroup(isExpanded: $coloursExpanded) {
                    ColorPicker("Ring", selection: colorBinding(\.ring.fillHex), supportsOpacity: false).settingAnchor("Ring")
                    SliderRow(title: "Ring tint", value: Binding(
                        get: { theme.ring.opacity }, set: { v in edit { $0.ring.opacity = v } }
                    ), range: 0...1, step: 0.05, format: SliderRow.percent)
                    ColorPicker("Lines and icons", selection: colorBinding(\.ring.strokeHex), supportsOpacity: false).settingAnchor("Lines and icons")
                    ColorPicker("Selected layout", selection: colorBinding(\.accentHex), supportsOpacity: false).settingAnchor("Selected layout")
                    ColorPicker("Grid", selection: colorBinding(\.ring.gridHex), supportsOpacity: false).settingAnchor("Grid")
                    Divider()
                    ColorPicker("Snap preview", selection: colorBinding(\.previewHex), supportsOpacity: false).settingAnchor("Snap preview")
                    ColorPicker("Label", selection: colorBinding(\.labelHex), supportsOpacity: false).settingAnchor("Label")
                    ColorPicker("Label text", selection: colorBinding(\.labelTextHex), supportsOpacity: false).settingAnchor("Label text")
                    ColorPicker("Outline of the current frame", selection: colorBinding(\.outlineHex), supportsOpacity: false).settingAnchor("Outline of the current frame")
                    ColorPicker("Dimming", selection: colorBinding(\.dimHex), supportsOpacity: false).settingAnchor("Dimming")
                } label: {
                    HStack {
                        Text("Customise colours")
                        Spacer()
                        swatchDots
                    }
                }
            } header: {
                InfoHeader("Theme", info: "A theme saves these colours and your Window Preview settings. "
                    + (customIndex == nil
                        ? "Built-in themes never change: when you change a colour, Tessera saves it as “\(Self.editedName)”."
                        : "Changes save to “\(theme.name)” as you make them."))
            }

            RingLookSections(model: model)

            ResetSection(keeps: "Keeps your saved themes and preview settings.",
                         changes: "Returns to the “\(Theme.default.name)” theme and follows the system’s light or dark appearance. You’ll lose your choices for the Ring’s icons, labels, background, grid and hints.") {
                var next = model.settings
                next.appearance = .system
                next.themeName = Theme.default.name
                next.ring.takeLook(from: .default)
                model.settings = next
            }
        }
        .formStyle(.grouped)
        .onChange(of: highlight, initial: true) { _, id in
            if let id, Self.colourAnchors.contains(where: { id == "overlay/\($0)" }) { coloursExpanded = true }
        }
        .sheet(isPresented: $savingTheme) {
            SaveThemeSheet(existingCustomNames: model.settings.customThemes.map(\.name)) { name in
                saveTheme(named: name)
            }
        }
    }

    private var swatchDots: some View {
        HStack(spacing: 4) {
            ForEach(Array([theme.ring.fillHex, theme.accentHex, theme.previewHex, theme.labelHex].enumerated()), id: \.offset) { _, hex in
                Circle()
                    .fill(Color(hex: hex))
                    .overlay(Circle().strokeBorder(.primary.opacity(0.2), lineWidth: 0.5))
                    .frame(width: 11, height: 11)
            }
        }
        .accessibilityHidden(true)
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

    private func saveTheme(named name: String) {
        var saved = theme
        saved.name = name
        saved.preview = model.settings.preview
        model.settings.customThemes.removeAll { $0.name == saved.name }
        model.settings.customThemes.append(saved)
        model.settings.themeName = saved.name
    }
}

private struct SaveThemeSheet: View {
    let existingCustomNames: [String]
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
    private var nameTakenByBuiltIn: Bool { Theme.builtIn.contains { $0.name == trimmed } }
    private var nameReserved: Bool { trimmed == SettingsModel.editedThemeName }
    private var canSave: Bool { !(trimmed.isEmpty || nameTakenByBuiltIn || nameReserved) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save Current Look as Theme").font(.headline)
            TextField("Theme name", text: $name, prompt: Text("Theme name"))
                .textFieldStyle(.roundedBorder)
                .onSubmit { save() }
            if nameTakenByBuiltIn {
                Caption("\(trimmed) is a built-in theme. Pick another name.")
            } else if nameReserved {
                Caption("“\(trimmed)” holds your unsaved colour changes. Pick another name.")
            } else if existingCustomNames.contains(trimmed) {
                Caption("Saving replaces the theme named “\(trimmed)”.")
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Theme") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func save() {
        guard canSave else { return }
        onSave(trimmed)
        dismiss()
    }
}

#Preview {
    OverlayPane(model: SettingsModel())
}
