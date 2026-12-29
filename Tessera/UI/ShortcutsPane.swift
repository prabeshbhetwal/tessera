import SwiftUI
import TesseraCore

/// Global hotkeys and their command bindings.
struct ShortcutsPane: View {
    @Bindable var model: SettingsModel
    var navigation: SettingsNavigation
    var showLayoutDemo: (String) -> Void = { _ in }
    @State private var systemHotkeys: Set<Hotkey> = []

    private static let placeholder = HotkeyBinding(id: "", hotkey: .none, command: .undo, enabled: false)

    static func conflicts(in settings: TesseraSettings, systemHotkeys: Set<Hotkey>) -> [String: String] {
        let recorded = settings.usableHotkeys.filter { !$0.hotkey.isNone }
        let cycleNames = Set(settings.cycles.map(\.name))
        var conflicts = HotkeyTable.conflicts(recorded, chord: settings.trigger, systemHotkeys: systemHotkeys,
                                              ringKeyNavigation: settings.ringKeyNavigation, columnKeys: KeyNames.columnKeys)
        for binding in settings.hotkeys {
            if case let .cycle(name) = binding.command, !cycleNames.contains(name) {
                conflicts[binding.id] = "Cycle \(name) is missing. Choose another cycle or remove this shortcut."
            }
            if case let .applyLayout(name) = binding.command, settings.namedLayout(name) == nil {
                conflicts[binding.id] = "Layout \(name) is missing. Choose another layout or remove this shortcut."
            }
        }
        return conflicts
    }

    var body: some View {
        let cycleNames = model.settings.cycles.map(\.name)
        let conflicts = Self.conflicts(in: model.settings, systemHotkeys: systemHotkeys)
        Form {
            Section {
                Toggle("Enable global shortcuts", isOn: $model.settings.hotkeysEnabled).settingAnchor("Enable global shortcuts")
                Button("Add Shortcut") { navigation.addShortcut(to: model) }
                    .disabled(!model.settings.hotkeysEnabled)
                    .settingAnchor("Add Shortcut")
                if let id = navigation.newShortcutID, let item = model.settings.hotkeys.first(where: { $0.id == id }) {
                    row(item, conflict: conflicts[id], cycleNames: cycleNames)
                        .id(id)
                        .disabled(!model.settings.hotkeysEnabled)
                }
            } header: {
                InfoHeader("Shortcuts", info: "Click a shortcut, or select it and press Space, then type the new one. Esc cancels, Delete clears. Warnings identify shortcuts that may be intercepted. With duplicates, only the first enabled action runs.")
            } footer: {
                if !model.settings.hotkeysEnabled {
                    Footer("All shortcuts are paused. Set the Ring trigger in Ring › Trigger.")
                }
            }

            if let draft = navigation.shortcutDraft {
                Section(draft.command.hotkeyGroup == .cycles ? "New cycle shortcut" : "New layout shortcut") {
                    HStack {
                        Text(draft.command.summary)
                        Spacer()
                        HotkeyRecorder(title: "Shortcut for \(draft.command.summary)", hotkey: Binding(
                            get: { .none },
                            set: { navigation.saveCycleShortcut($0, draftID: draft.id, model: model) }
                        ), requestFocus: true)
                        Button("Discard") { navigation.shortcutDraft = nil }
                    }
                    .settingAnchor(SettingsNavigation.shortcutAnchor(draft.id))
                    .disabled(!model.settings.hotkeysEnabled)
                }
            }

            ForEach(HotkeyGroup.allCases, id: \.self) { group in
                let items = model.settings.hotkeys.filter { $0.id != navigation.newShortcutID && $0.command.hotkeyGroup == group }
                if !items.isEmpty {
                    Section(group.rawValue) {
                        ForEach(items) { item in
                            row(item, conflict: conflicts[item.id], cycleNames: cycleNames)
                        }
                    }
                    .disabled(!model.settings.hotkeysEnabled)
                }
            }

            ResetSection(keeps: "Keeps shortcuts you added.", changes: "You’ll lose the keys and actions you changed on built-in shortcuts. Any you removed come back, and global shortcuts turn on.") {
                navigation.shortcutDraft = nil
                navigation.newShortcutID = nil
                let defaultIDs = Set(HotkeyBinding.defaults.map(\.id))
                model.settings.hotkeys = HotkeyBinding.defaults + model.settings.hotkeys.filter { !defaultIDs.contains($0.id) }
                model.settings.hotkeysEnabled = true
            }
        }
        .formStyle(.grouped)
        .onDisappear {
            navigation.shortcutDraft = nil
            navigation.newShortcutID = nil
        }
        .onAppear { systemHotkeys = SystemHotkeys.enabled() }
    }

    /// Looks the binding up by id so a row never indexes past a removal.
    private func binding(for id: String) -> Binding<HotkeyBinding> {
        Binding(
            get: { model.settings.hotkeys.first { $0.id == id } ?? Self.placeholder },
            set: { new in
                if let i = model.settings.hotkeys.firstIndex(where: { $0.id == id }) { model.settings.hotkeys[i] = new }
            }
        )
    }

    private func row(_ item: HotkeyBinding, conflict: String?, cycleNames: [String]) -> some View {
        HotkeyRow(
            binding: binding(for: item.id),
            conflict: conflict,
            cycleNames: cycleNames,
            layoutNames: model.settings.namedLayouts.map(\.name),
            preview: item.enabled && !item.hotkey.isNone && item.target(cycles: model.settings.cycles) != nil
                ? { showLayoutDemo(item.id) } : nil,
            remove: {
                if navigation.newShortcutID == item.id { navigation.newShortcutID = nil }
                model.settings.hotkeys.removeAll { $0.id == item.id }
            }
        )
        .settingAnchor(SettingsNavigation.shortcutAnchor(item.id))
    }
}

private struct HotkeyRow: View {
    @Binding var binding: HotkeyBinding
    let conflict: String?
    let cycleNames: [String]
    let layoutNames: [String]
    let preview: (() -> Void)?
    let remove: () -> Void
    @State private var confirmingRemoval = false
    @Environment(\.settingsHighlight) private var highlight

    var body: some View {
        let summary = binding.command.summary
        DisclosureGroup {
            CommandEditor(command: $binding.command, cycleNames: cycleNames, layoutNames: layoutNames)
            if let preview { Button("Preview Layout", action: preview) }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Toggle("Enabled", isOn: $binding.enabled)
                        .labelsHidden()
                        .disabled(binding.hotkey.isNone)
                        .accessibilityLabel("Enable \(summary)")
                    Text(summary)
                    Spacer()
                    if conflict != nil {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                    }
                    HotkeyRecorder(title: "Shortcut for \(summary)", hotkey: Binding(
                        get: { KeyNames.columnKeys.bindings(for: binding).first?.hotkey ?? binding.hotkey },
                        set: { binding.hotkey = $0; binding.enabled = !$0.isNone }
                    ), requestFocus: highlight == "shortcuts/\(SettingsNavigation.shortcutAnchor(binding.id))")
                    Button { confirmingRemoval = true } label: { Image(systemName: "minus.circle") }
                        .confirmationDialog("Remove the shortcut for \(summary)?", isPresented: $confirmingRemoval, titleVisibility: .visible) {
                            Button("Remove Shortcut", role: .destructive, action: remove)
                            Button("Cancel", role: .cancel) {}
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove \(summary)")
                        .help("Remove this shortcut")
                }
                if let conflict {
                    Caption(conflict).accessibilityLabel("Warning: \(conflict)")
                }
            }
        }
    }
}
