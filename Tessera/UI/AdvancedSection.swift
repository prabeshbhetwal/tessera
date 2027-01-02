import AppKit
import os
import SwiftUI
import TesseraCore
import UniformTypeIdentifiers

/// Local automation permissions, the CLI helper and portable settings.
/// Failures show a plain sentence with a way to retry; the raw error goes to the log, never to the user.
struct AutomationPane: View {
    @Bindable var model: SettingsModel
    @State private var importing = false
    private struct ImportReview {
        let url: URL
        let reviewed: SettingsStore.ReviewedImport

        var message: String {
            let summary = "Tessera will back up your current settings before importing “\(url.lastPathComponent)”."
            let repairs = reviewed.repairs
            guard !repairs.isEmpty else { return summary }
            let notes = repairs.prefix(6).joined(separator: "\n")
            let more = repairs.count - min(repairs.count, 6)
            let noun = more == 1 ? "repair" : "repairs"
            return "\(summary)\n\n\(notes)" + (more == 0 ? "" : "\nPlus \(more) more \(noun).")
        }
    }

    @State private var pendingImport: ImportReview?
    @State private var reviewingImport = false
    @State private var confirmingImport = false
    @State private var ioMessage: Outcome?
    /// Read off the main thread when the pane appears, after each install or uninstall and on return to the app.
    @State private var cli = CLIStatusModel()
    @State private var cliStatusRequest = 0
    @Environment(\.appearsActive) private var appearsActive
    private var cliInstalled: Bool { cli.status?.installed == true }
    @State private var cliMessage: CLIOutcome?
    @State private var socketFailure = SocketServer.lastFailureMessage
    @AppStorage(AppDelegate.urlAutomationEnabledKey) private var urlAutomationEnabled = false

    private static let log = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "settings-ui")

    var body: some View {
        Form {
            Section {
                Toggle("Allow URL automation", isOn: $urlAutomationEnabled)
                    .settingAnchor("Allow URL automation")
            } header: {
                InfoHeader("URL automation", info: "Allows links from websites and apps to move windows or change layouts on this Mac.")
            }
            Section {
                if let socketFailure {
                    Callout(.warning, socketFailure)
                }
                HStack(spacing: 10) {
                    Button(cliInstalled ? "Reinstall Command-Line Tool" : "Install Command-Line Tool", action: installCLI)
                        .settingAnchor("Install Command-Line Tool")
                        .disabled(cli.status == nil)
                    if cliInstalled {
                        Button("Uninstall", role: .destructive, action: uninstallCLI)
                    }
                    if cli.status == nil {
                        ProgressView().controlSize(.small).accessibilityLabel("Checking the command-line tool")
                    }
                    Spacer()
                }
                switch cliMessage {
                case .installed(let folder):
                    pathCallout(folder: folder, headline: "Installed. If your shell can’t find tessera, add \(folder) to your PATH:")
                case .uninstalled:
                    Callout(.success, "Removed the tessera command-line link.")
                case .failed(let reason, let retry):
                    Callout(.warning, reason) {
                        Button("Try Again") {
                            switch retry {
                            case .install: installCLI()
                            case .uninstall: uninstallCLI()
                            }
                        }
                        .controlSize(.small)
                    }
                case nil:
                    if cliInstalled, cli.status?.pathConfigured == false {
                        let folder = CLIInstaller.linkURL.deletingLastPathComponent().path(percentEncoded: false)
                        pathCallout(folder: folder, headline: "Installed. Add \(folder) to your PATH so your shell can find tessera:")
                    }
                }
            } header: {
                Text("Command-line tool")
            }
            Section {
                Button("Export Settings…", action: exportSettings)
                    .settingAnchor("Export settings…")
                Button("Import Settings…") { importing = true }
                    .fileImporter(isPresented: $importing, allowedContentTypes: [.json], onCompletion: chooseSettingsFile)
                    .disabled(reviewingImport)
                    .settingAnchor("Import settings…")
                    .confirmationDialog("Replace your settings?", isPresented: $confirmingImport,
                                        titleVisibility: .visible, presenting: pendingImport) { review in
                        Button("Import Settings", role: .destructive) { replaceSettings(with: review.reviewed) }
                        Button("Cancel", role: .cancel) { pendingImport = nil }
                    } message: { review in
                        Text(review.message)
                    }
                if let ioMessage { ioCallout(ioMessage) }
            } header: {
                InfoHeader("Settings files", info: "Import an exported JSON file to replace your preferences. Tessera first backs up your current settings. URL automation and login registration stay local to this Mac.")
            }
        }
        .formStyle(.grouped)
        .task(id: cliStatusRequest) {
            await cli.refresh()
            socketFailure = SocketServer.lastFailureMessage
        }
        // The link or the shell's startup files may have been changed in Terminal meanwhile.
        .onChange(of: appearsActive) { _, active in if active { cliStatusRequest += 1 } }
    }

    @ViewBuilder private func ioCallout(_ outcome: Outcome) -> some View {
        switch outcome {
        case .success(let text):
            Callout(.success, text)
        case .failure(let text, let retry):
            Callout(.warning, text) {
                Button(retry == .export ? "Try Again" : "Choose Another File…") {
                    if retry == .export { exportSettings() } else { importing = true }
                }
                .controlSize(.small)
            }
        }
    }

    private func exportSettings() {
        Task { @MainActor in
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = "Tessera Settings.json"
            let response: NSApplication.ModalResponse
            if let window = NSApp.keyWindow {
                response = await panel.beginSheetModal(for: window)
            } else {
                response = await panel.begin()
            }
            guard response == .OK, let url = panel.url else { return }
            do {
                guard let save = model.exportSettings else { throw CocoaError(.fileWriteUnknown) }
                try await save(url)
                ioMessage = .success("Settings exported.")
            } catch SettingsError.invalid(let problem) {
                ioMessage = .failure(problem, retry: .export)
            } catch {
                Self.log.error("Settings export failed: \(error.localizedDescription, privacy: .private)")
                ioMessage = .failure("Couldn’t export the settings. Choose another folder and try again.", retry: .export)
            }
        }
    }

    private func chooseSettingsFile(_ result: Result<URL, any Error>) {
        guard !reviewingImport else { return }
        reviewingImport = true
        Task {
            defer { reviewingImport = false }
            do {
                let url = try result.get()
                guard let inspect = model.inspectImport else { throw CocoaError(.fileReadUnknown) }
                pendingImport = ImportReview(url: url, reviewed: try await inspect(url, true))
                confirmingImport = true
            } catch SettingsError.invalid(let problem) {
                ioMessage = .failure("Import wasn’t saved: \(problem)", retry: .importing)
            } catch {
                guard !Self.cancelled(error) else { return }
                Self.log.error("Couldn't review settings: \(error.localizedDescription, privacy: .private)")
                ioMessage = .failure("Couldn’t open that settings file. Pick a JSON file exported from Tessera.", retry: .importing)
            }
        }
    }

    private func replaceSettings(with reviewed: SettingsStore.ReviewedImport) {
        pendingImport = nil
        Task {
            do {
                guard let apply = model.applyReviewedImport else { throw CocoaError(.fileWriteUnknown) }
                let repairs = try await apply(reviewed)
                let backup = "Settings imported. Previous settings were backed up in Tessera’s settings folder."
                let noun = repairs.count == 1 ? "setting" : "settings"
                ioMessage = .success(repairs.isEmpty ? backup : "\(backup) Repaired \(repairs.count) \(noun).")
            } catch SettingsError.invalid(let problem) {
                ioMessage = .failure("Import wasn’t saved: \(problem)", retry: .importing)
            } catch let conflict as SettingsStore.ExternalChange {
                ioMessage = .failure(conflict.localizedDescription, retry: .importing)
            } catch {
                guard !Self.cancelled(error) else { return }
                Self.log.error("Settings import failed: \(error.localizedDescription, privacy: .private)")
                ioMessage = .failure("Couldn’t import those settings. Check that the file is readable and try again.", retry: .importing)
            }
        }
    }

    @ViewBuilder private func pathCallout(folder: String, headline: String) -> some View {
        let exportLine = "export PATH=\"\(folder):$PATH\""
        Callout(.success, headline)
        // The copy action sits on the line it copies.
        HStack(spacing: 6) {
            Text(exportLine)
                .font(.callout.monospaced())
                .textSelection(.enabled)
            CopyButton(text: exportLine, label: "Copy command")
            Spacer(minLength: 0)
        }
    }

    /// Every change is followed by a fresh read, and any read from before it is dropped.
    private func changeCLI(_ change: () -> Void) {
        cli.invalidate()
        change()
        cliStatusRequest += 1
    }

    private func installCLI() { changeCLI(install) }
    private func uninstallCLI() { changeCLI(uninstall) }

    private func install() {
        switch CLIInstaller.install() {
        case .success(let url):
            cliMessage = .installed(folder: url.deletingLastPathComponent().path(percentEncoded: false))
        case .failure(let error):
            Self.log.error("Command-line tool install failed: \(error.localizedDescription, privacy: .private)")
            cliMessage = .failed(cliFailure(error), retry: .install)
        }
    }

    private func uninstall() {
        switch CLIInstaller.uninstall() {
        case .success:
            cliMessage = .uninstalled
        case .failure(let error):
            Self.log.error("Command-line tool uninstall failed: \(error.localizedDescription, privacy: .private)")
            let message = (error as? CLIInstaller.InstallError)?.errorDescription
                ?? "Couldn’t remove the command-line tool link. Check folder permissions and try again."
            cliMessage = .failed(message, retry: .uninstall)
        }
    }

    private func cliFailure(_ error: Error) -> String {
        switch error as? CLIInstaller.InstallError {
        case .missingBinary: "The command-line tool is missing from this copy of Tessera. Reinstall Tessera, then try again."
        case .occupied: "Another file named tessera is already in that folder. Remove or rename it, then try again."
        case .retained: error.localizedDescription
        case nil: "Couldn’t install the command-line tool. Check that the folder is writable, then try again."
        }
    }

    private static func cancelled(_ error: Error) -> Bool { (error as? CocoaError)?.code == .userCancelled }
}

/// Outcome shown under a button, so the callout's kind never depends on sniffing the text.
enum Outcome: Equatable {
    enum Retry { case export, importing }

    case success(String)
    case failure(String, retry: Retry)
}

enum CLIOutcome: Equatable {
    enum Retry { case install, uninstall }

    case installed(folder: String)
    case uninstalled
    case failed(String, retry: Retry)
}
