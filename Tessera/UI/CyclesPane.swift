import SwiftUI
import TesseraCore

/// Named cycles (M2 spec §4): a hotkey that runs a cycle steps through its targets on repeated presses.
struct CyclesPane: View {
    @Bindable var model: SettingsModel
    var showPreview: () -> Void = {}
    @Environment(\.settingsInspector) private var navigation

    var body: some View {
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
                    } else if navigation != nil {
                        Caption(model.settings.hotkeysEnabled
                            ? "To assign a shortcut, choose Add Hotkey, then Run Cycle and the cycle’s name. Record the keys in that row."
                            : "Turn on Use global hotkeys in Shortcuts to use your cycle shortcuts.")
                        Button("Open Shortcuts", action: openShortcuts)
                            .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)
            }
            CyclesEditor(cycles: $model.editableCycles, showPreview: showPreview)
            ResetSection { model.updateCycles(Cycle.defaults) }
        }
        .formStyle(.grouped)
    }

    private func openShortcuts() {
        let title = model.settings.hotkeysEnabled ? "Add Hotkey" : "Use global hotkeys"
        if let entry = SettingsCatalog.entries.first(where: { $0.id == "shortcuts/\(title)" }) {
            navigation?.reveal(entry)
        } else {
            navigation?.pane = .shortcuts
        }
    }
}

#Preview {
    CyclesPane(model: SettingsModel())
}
