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
                VStack(alignment: .leading, spacing: 8) {
                    Label("One shortcut, several layouts", systemImage: "arrow.triangle.2.circlepath")
                        .font(.callout.weight(.semibold))
                    Text("Press the same shortcut again within two seconds on the same window to advance. The cycle returns to the start after the last layout.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.settings.cycles.isEmpty {
                        Caption("Add a cycle and its steps below.")
                    } else if let navigation, !model.settings.hotkeysEnabled {
                        Caption("Global shortcuts are paused. Turn them on in Shortcuts to set and use cycle shortcuts.")
                        Button("Open Shortcuts") {
                            if let entry = SettingsCatalog.entries.first(where: { $0.id == "shortcuts/Enable global shortcuts" }) {
                                navigation.reveal(entry)
                            }
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)
            }
            CyclesEditor(cycles: $model.editableCycles, showPreview: showPreview, recordedShortcuts: recorded,
                         openShortcut: model.settings.hotkeysEnabled && navigation != nil
                            ? { name in navigation?.revealCycleShortcut(name, model: model) } : nil)
            ResetSection { model.updateCycles(Cycle.defaults) }
        }
        .formStyle(.grouped)
    }
}

#Preview {
    CyclesPane(model: SettingsModel())
}
