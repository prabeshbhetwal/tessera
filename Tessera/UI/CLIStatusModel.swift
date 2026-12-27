import Observation

/// Whether the command-line tool's link is installed and its folder is on the shell's PATH, as last read off the
/// main thread (the PATH check reads shell startup files). Unknown until a read lands, and again after an install
/// or uninstall until the next one does, so the pane never shows the state from before the change.
@MainActor
@Observable
final class CLIStatusModel {
    struct Status: Equatable, Sendable {
        let installed: Bool
        let pathConfigured: Bool
    }

    /// Nil while unknown.
    private(set) var status: Status?
    @ObservationIgnored private var reads = 0
    /// Stands in for the file system in checks.
    @ObservationIgnored var read: @Sendable () async -> Status = {
        await Task.detached(priority: .userInitiated) {
            Status(installed: CLIInstaller.isInstalled, pathConfigured: CLIInstaller.isLinkFolderConfiguredInShell)
        }.value
    }

    /// Reads the status again. An older read finishing after a newer one or after a change is dropped.
    func refresh() async {
        reads += 1
        let mine = reads
        let next = await read()
        guard !Task.isCancelled, mine == reads, next != status else { return }
        status = next
    }

    /// The link was just changed on disk: forget the old answer and drop any read already under way.
    func invalidate() {
        reads += 1
        if status != nil { status = nil }
    }
}
