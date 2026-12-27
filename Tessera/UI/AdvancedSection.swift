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
        let repairs: [String]

        var message: String {
            let summary = "Tessera will back up your current settings before importing “\(url.lastPathComponent)”."
            guard !repairs.isEmpty else { return summary }
            let notes = repairs.prefix(6).joined(separator: "\n")
            let more = repairs.count - min(repairs.count, 6)
            return "\(summary)\n\n\(notes)" + (more == 0 ? "" : "\nPlus \(more) more repairs.")
        }
    }

    @State private var pendingImport: ImportReview?
    @State private var reviewingImport = false
    @State private var confirmingImport = false
    @State private var ioMessage: Outcome?
    // Read off the main thread when the section appears (the shell check reads startup files).
    @State private var cliInstalled = false
    @State private var cliPathConfigured = true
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
                    if cliInstalled {
                        Button("Uninstall", role: .destructive, action: uninstallCLI)
                    }
                    Spacer()
                }
                switch cliMessage {
                case .installed(let folder):
                    pathCallout(folder: folder, headline: "Installed. If your shell can’t find tessera, add \(folder) to your PATH:")
                case .uninstalled:
                    Callout(.success, "Removed the tessera command-line link.")
                case .failed(let reason):
                    Callout(.warning, reason) {
                        Button("Try Again", action: installCLI).controlSize(.small)
                    }
                case nil:
                    if cliInstalled && !cliPathConfigured {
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
                        Button("Import Settings", role: .destructive) { replaceSettings(from: review.url) }
                        Button("Cancel", role: .cancel) {}
                    } message: { review in
                        Text(review.message)
                    }
                if let ioMessage { ioCallout(ioMessage) }
            } header: {
                InfoHeader("Settings files", info: "Import an exported JSON file to replace your preferences. Tessera first backs up your current settings. URL automation and login registration stay local to this Mac.")
            }
        }
        .formStyle(.grouped)
        .task { await refreshCLIStatus() }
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
                pendingImport = ImportReview(url: url, repairs: try await inspect(url, true))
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

    private func replaceSettings(from url: URL) {
        Task {
            do {
                guard let apply = model.importSettings else { throw CocoaError(.fileWriteUnknown) }
                let repairs = try await apply(url, true)
                let backup = "Settings imported. Previous settings were backed up in Tessera’s settings folder."
                ioMessage = .success(repairs.isEmpty ? backup : "\(backup) Repaired \(repairs.count) settings.")
            } catch SettingsError.invalid(let problem) {
                ioMessage = .failure("Import wasn’t saved: \(problem)", retry: .importing)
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

    private func refreshCLIStatus() async {
        let status = await Task.detached(priority: .userInitiated) {
            (installed: CLIInstaller.isInstalled, configured: CLIInstaller.isLinkFolderConfiguredInShell)
        }.value
        cliInstalled = status.installed
        cliPathConfigured = status.configured
        socketFailure = SocketServer.lastFailureMessage
    }

    private func installCLI() {
        defer { Task { await refreshCLIStatus() } }
        switch CLIInstaller.install() {
        case .success(let url):
            cliMessage = .installed(folder: url.deletingLastPathComponent().path(percentEncoded: false))
        case .failure(let error):
            Self.log.error("Command-line tool install failed: \(error.localizedDescription, privacy: .private)")
            cliMessage = .failed(cliFailure(error))
        }
    }

    private func uninstallCLI() {
        defer { Task { await refreshCLIStatus() } }
        switch CLIInstaller.uninstall() {
        case .success:
            cliMessage = .uninstalled
        case .failure(let error):
            Self.log.error("Command-line tool uninstall failed: \(error.localizedDescription, privacy: .private)")
            cliMessage = .failed("Couldn’t remove the command-line tool link. Check folder permissions and try again.")
        }
    }

    private func cliFailure(_ error: Error) -> String {
        switch error as? CLIInstaller.InstallError {
        case .missingBinary: "The command-line tool is missing from this copy of Tessera. Reinstall Tessera, then try again."
        case .occupied: "Another file named tessera is already in that folder. Remove or rename it, then try again."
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
    case installed(folder: String)
    case uninstalled
    case failed(String)
}
