import SwiftUI
import TesseraCore

/// Settings › Splits › Restore My Desk: the button, whether Tessera remembers, and forgetting what it has.
struct RestoreDeskSection: View {
    @Bindable var model: SettingsModel
    let displays: [DisplayContext]
    @State private var confirmingForget = false
    @State private var result: String?

    static let info = "Tessera remembers where your windows settle on each set of displays you connect. It only ever moves them "
        + "back when you choose Restore My Desk. What it remembers is each window’s app, display and position, never its title. "
        + "It stays on this Mac and is never part of exported settings."

    var body: some View {
        Section {
            LabeledContent {
                Button("Restore My Desk") { Task { result = await CommandBridge.reportToSettings(.restoreDesk) } }
            } label: {
                Text("Remembered arrangement")
                Caption(remembered)
            }
            .settingAnchor("Restore desk")
            Toggle("Remember where windows settle", isOn: $model.settings.remembersDesk)
                .settingAnchor("Remember where windows settle")
            HStack {
                Spacer()
                Button("Forget Remembered Desks…", role: .destructive) { confirmingForget = true }
                    .disabled(model.deskMemory.desks.isEmpty)
                    .settingAnchor("Forget Remembered Desks…")
                    .confirmationDialog("Forget where your windows were?", isPresented: $confirmingForget, titleVisibility: .visible) {
                        Button("Forget", role: .destructive) {
                            result = nil
                            model.forgetDesks?()
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Restore My Desk has nothing to put back until your windows settle again. Named layouts stay.")
                    }
            }
        } header: {
            InfoHeader("Restore My Desk", info: Self.info)
        } footer: {
            if let result {
                Footer(result)
            } else if !model.settings.remembersDesk {
                Footer("Tessera isn’t remembering where windows settle. Anything it remembered earlier can still be restored or forgotten.")
            }
        }
    }

    /// What the button would put back.
    private var remembered: String {
        guard let desk = model.deskMemory.desk(for: DeskMemory.key(for: displays)) else {
            return "Nothing remembered yet for the displays connected now."
        }
        let windows = desk.windows.count == 1 ? "1 window" : "\(desk.windows.count) windows"
        return "\(windows), settled \(desk.updated.formatted(.relative(presentation: .named)))"
    }
}
