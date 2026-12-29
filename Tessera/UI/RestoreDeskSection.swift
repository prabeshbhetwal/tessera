import SwiftUI
import TesseraCore

/// Settings › Splits › Restore My Desk: the button, whether Tessera remembers, and forgetting what it has.
struct RestoreDeskSection: View {
    @Bindable var model: SettingsModel
    let displays: [DisplayContext]
    @State private var confirmingForget = false
    @State private var result: String?

    static let info = "For each set of displays you connect, Tessera remembers the last \(DeskMemory.historyCapacity) different "
        + "arrangements your windows settled in. Restore My Desk goes to the newest one that differs from what’s on screen. "
        + "Choose it again before anything else moves a window to go back one further. Nothing moves until you choose it. "
        + "What it remembers is each window’s app, display and position, never its title. It stays on this Mac and is never part of exported settings."

    var body: some View {
        Section {
            LabeledContent {
                Button("Restore My Desk") { Task { result = await CommandBridge.reportToSettings(.restoreDesk) } }
            } label: {
                Text("Remembered arrangements")
                Caption(remembered)
            }
            .settingAnchor("Restore desk")
            Toggle("Remember where windows settle", isOn: $model.settings.remembersDesk)
                .settingAnchor("Remember where windows settle")
            HStack {
                Spacer()
                Button("Forget Remembered Desks…", role: .destructive) { confirmingForget = true }
                    .disabled(!model.hasDeskFile && model.deskMemory.desks.isEmpty)
                    .settingAnchor("Forget Remembered Desks…")
                    .confirmationDialog("Forget where your windows were?", isPresented: $confirmingForget, titleVisibility: .visible) {
                        Button("Forget", role: .destructive) {
                            Task {
                                let message = await model.forgetDesks?() ?? "Tessera has forgotten where your windows were."
                                result = message
                                AccessibilityNotification.Announcement(message).post()
                            }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(Self.forgetMessage(remembering: model.settings.remembersDesk))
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

    static func forgetMessage(remembering: Bool) -> String {
        (remembering ? "Restore My Desk has nothing to put back until your windows settle again."
            : "Restore My Desk will have nothing to put back, because Tessera isn’t remembering new arrangements.")
            + " Named layouts stay."
    }

    /// How many arrangements there are to go back through, and when the newest settled.
    private var remembered: String {
        let history = model.deskMemory.history(for: DeskMemory.key(for: displays))
        guard let newest = history.first else {
            return "Nothing remembered yet for the displays connected now."
        }
        let from = DeskTime.text(newest.updated)
        return history.count == 1 ? "1 arrangement, from \(from)" : "\(history.count) arrangements, the newest from \(from)"
    }
}
