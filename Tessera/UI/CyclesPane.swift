import SwiftUI
import TesseraCore

/// Named cycles (M2 spec §4): a hotkey that runs a cycle steps through its targets on repeated presses.
struct CyclesPane: View {
    @Bindable var model: SettingsModel
    var showPreview: () -> Void = {}
    @Environment(\.settingsInspector) private var navigation

    var body: some View {
        let recorded = Set(model.settings.hotkeys.compactMap { binding -> String? in
            guard !binding.hotkey.isNone, case .cycle(let name) = binding.command else { return nil }
            return name
        })
        Form {
            Section {
                if model.settings.cycles.isEmpty {
                    Caption("Add a cycle and its steps below.")
                } else if let navigation, !model.settings.hotkeysEnabled {
                    Callout(.info, "Global shortcuts are paused.") {
                        Button("Open Shortcuts") {
                            if let entry = SettingsCatalog.entries.first(where: { $0.id == "shortcuts/Enable global shortcuts" }) {
                                navigation.reveal(entry)
                            }
                        }
                    }
                }
            } header: {
                InfoHeader("Cycle steps", info: CyclesEditor.info)
            }
            CyclesEditor(cycles: $model.editableCycles, showPreview: showPreview, recordedShortcuts: recorded,
                         openShortcut: model.settings.hotkeysEnabled && navigation != nil
                            ? { name in navigation?.revealCycleShortcut(name, model: model) } : nil)
            ResetSection(changes: "Replaces all \(model.settings.cycles.count) cycles with the defaults. Shortcuts for removed cycles will be disabled.") {
                model.updateCycles(Cycle.defaults)
            }
        }
        .formStyle(.grouped)
    }
}

#Preview {
    CyclesPane(model: SettingsModel())
}
