import SwiftUI
import TesseraCore

/// Global hotkeys and their command bindings.
struct ShortcutsPane: View {
    @Bindable var model: SettingsModel
    var showLayoutDemo: (String) -> Void = { _ in }
    @State private var systemHotkeys: Set<Hotkey> = []

    private static let placeholder = HotkeyBinding(id: "", hotkey: .none, command: .undo, enabled: false)

    private var conflicts: [String: String] {
        let recorded = model.settings.hotkeys.filter { !$0.hotkey.isNone }
        let cycleNames = Set(model.settings.cycles.map(\.name))
        var conflicts = HotkeyTable.conflicts(recorded, chord: model.settings.trigger, systemHotkeys: systemHotkeys,
                                              ringKeyNavigation: model.settings.ringKeyNavigation)
        for binding in model.settings.hotkeys {
            if case let .cycle(name) = binding.command, !cycleNames.contains(name) {
                conflicts[binding.id] = "Cycle \(name) is missing. Choose another cycle or remove this shortcut."
            }
        }
        return conflicts
    }

    var body: some View {
        let cycleNames = model.settings.cycles.map(\.name)
        let conflicts = self.conflicts
        Form {
            Section {
                Toggle("Enable global shortcuts", isOn: $model.settings.hotkeysEnabled).settingAnchor("Enable global shortcuts")
                Button("Add Shortcut", action: addHotkey)
                    .disabled(!model.settings.hotkeysEnabled)
                    .settingAnchor("Add Shortcut")
            } header: {
                InfoHeader("Shortcuts", info: "Click a shortcut, or select it and press Space, then type the new one. Esc cancels, Delete clears. Warnings identify shortcuts that may be intercepted. With duplicates, only the first enabled action runs.")
            } footer: {
                if !model.settings.hotkeysEnabled {
                    Footer("All shortcuts are paused. The ring still works; set its trigger in Ring › Trigger.")
                }
            }

            ForEach(HotkeyGroup.allCases, id: \.self) { group in
                let items = model.settings.hotkeys.filter { $0.command.hotkeyGroup == group }
                if !items.isEmpty {
                    Section(group.rawValue) {
                        ForEach(items) { item in
                            HotkeyRow(
                                binding: binding(for: item.id),
                                conflict: conflicts[item.id],
                                cycleNames: cycleNames,
                                preview: item.enabled && !item.hotkey.isNone && item.target(cycles: model.settings.cycles) != nil
                                    ? { showLayoutDemo(item.id) } : nil,
                                remove: { model.settings.hotkeys.removeAll { $0.id == item.id } }
                            )
                            .settingAnchor(SettingsNavigation.shortcutAnchor(item.id))
                        }
                    }
                    .disabled(!model.settings.hotkeysEnabled)
                }
            }

            ResetSection(keeps: "Keeps shortcuts you added.") {
                let defaultIDs = Set(HotkeyBinding.defaults.map(\.id))
                model.settings.hotkeys = HotkeyBinding.defaults + model.settings.hotkeys.filter { !defaultIDs.contains($0.id) }
                model.settings.hotkeysEnabled = true
            }
        }
        .formStyle(.grouped)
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

    private func addHotkey() {
        model.settings.hotkeys.append(HotkeyBinding(
            id: UUID().uuidString, hotkey: .none, command: .apply(.action(.maximize), display: .current), enabled: false
        ))
    }
}

private struct HotkeyRow: View {
    @Binding var binding: HotkeyBinding
    let conflict: String?
    let cycleNames: [String]
    let preview: (() -> Void)?
    let remove: () -> Void

    var body: some View {
        let summary = binding.command.summary
        DisclosureGroup {
            CommandEditor(command: $binding.command, cycleNames: cycleNames)
            if let preview { Button("Preview layout", action: preview) }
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
                        get: { binding.hotkey },
                        set: { binding.hotkey = $0; binding.enabled = !$0.isNone }
                    ))
                    Button(action: remove) { Image(systemName: "minus.circle") }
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
