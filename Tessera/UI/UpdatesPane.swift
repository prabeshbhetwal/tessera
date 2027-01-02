import SwiftUI
import TesseraCore

/// Settings › Updates: the one place for update settings and the manual check (the menu bar item is the other way
/// to check). The toggles only write settings; `AppDelegate` applies them to Sparkle on change.
struct UpdatesPane: View {
    @Bindable var model: SettingsModel
    @ObservedObject private var updates = UpdateService.shared
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A beta build always accepts beta updates (`UpdateSettings.allowedChannels`), so the switch has no say there.
    static var alwaysBeta: Bool {
        UpdateSettings.isPrerelease(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
    }

    var body: some View {
        Form {
            Section {
                // Re-rendered each minute so "5 minutes ago" stays true while the settings window stays open.
                TimelineView(.everyMinute) { _ in
                    LabeledContent("Last checked",
                                   value: updates.lastUpdateCheckDate?.formatted(.relative(presentation: .named)) ?? "Never")
                }
                .settingAnchor("Last checked")
                // Read when the pane draws: checks are refused until the person reopens Tessera.
                if updates.replacedSinceLaunch {
                    Label(UpdateService.replacedMessage, systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                }
                HStack {
                    Button("Check for Updates") { updates.checkForUpdates() }
                        .disabled(!updates.canCheckForUpdates)
                        .settingAnchor("Check Now")
                    // Sparkle reports false while a check or update session runs, and before the updater has
                    // started, so the wording stays neutral rather than claiming a check is under way.
                    // Hide the spinner when a replaced build is already explaining why checks are paused.
                    if !updates.canCheckForUpdates, !updates.replacedSinceLaunch {
                        Group {
                            ProgressView().controlSize(.small)
                            Text("Waiting for the updater…").font(.caption).foregroundStyle(.secondary)
                        }
                        .transition(.opacity)
                    }
                    Spacer()
                }
                .animation(reduceMotion ? nil : SettingsMotion.quick, value: updates.canCheckForUpdates)
            }

            Section {
                Toggle("Check for updates automatically", isOn: $model.settings.updates.checkAutomatically)
                    .settingAnchor("Check for updates automatically")
                Picker("Frequency", selection: $model.settings.updates.interval) {
                    ForEach(UpdateInterval.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(!model.settings.updates.checkAutomatically)
                .settingAnchor("Frequency")
                // Sparkle ignores it while checks are off.
                Toggle("Download and install automatically", isOn: $model.settings.updates.installAutomatically)
                    .disabled(!model.settings.updates.checkAutomatically)
                    .settingAnchor("Download and install automatically")
                Group {
                    if Self.alwaysBeta {
                        LabeledContent("Update channel", value: "Beta")
                    } else {
                        Toggle("Include beta versions", isOn: $model.settings.updates.includeBetas)
                    }
                }
                .settingAnchor("Include beta versions")
            } header: {
                InfoHeader("Automatic updates", info: "Tessera checks that each update is genuine before installing it. Beta versions get new features first and may be less stable.")
            } footer: {
                if Self.alwaysBeta { Footer("Pre-release builds always receive beta updates.") }
            }

            ResetSection(changes: "Turns automatic checks on, once a week, and turns off automatic installation"
                         + (Self.alwaysBeta ? "." : " and beta versions.")) { model.settings.updates = UpdateSettings() }
        }
        .formStyle(.grouped)
        .onAppear { updates.refreshReplacedStatus() }
        .onChange(of: appearsActive) { _, active in if active { updates.refreshReplacedStatus() } }
    }
}

#Preview {
    UpdatesPane(model: SettingsModel())
}
