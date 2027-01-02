import Darwin
import Foundation

/// Symlinks the bundled `tessera` CLI into `~/.local/bin` from Settings › Advanced.
@MainActor
enum CLIInstaller {
    enum InstallError: LocalizedError {
        case missingBinary(URL)
        case occupied(URL)
        case retained(URL)

        var errorDescription: String? {
            switch self {
            case .missingBinary(let url): "The tessera tool is missing from the app bundle (\(url.path))."
            case .occupied(let url): "\(url.path) already exists and isn’t a link Tessera created. Remove it and try again."
            case .retained(let url): "Tessera couldn’t finish updating the command-line tool. The previous item is safe at \(url.path)."
            }
        }
    }

    /// The CLI inside the app. `Contents/Helpers`, not `Contents/MacOS`: on a case-insensitive
    /// volume `MacOS/tessera` would be the same file as the app's own `MacOS/Tessera`.
    nonisolated static var bundledURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/tessera")
    }

    /// Where the symlink goes. Show this (and that `~/.local/bin` must be on PATH) in the UI.
    nonisolated static var linkURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/tessera")
    }

    /// True when `linkURL` is a symlink to this app's bundled CLI.
    nonisolated static var isInstalled: Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path)) == bundledURL.path
    }

    /// The target Tessera last wrote into the link. A path alone can't prove who made a link (the user
    /// may point it at a stable /Applications/Tessera.app themselves), so ownership is this record.
    /// Every build shares the bundle id, hence the same defaults.
    private static let ownedTargetKey = "cliLinkTarget"

    /// True when the link exists and still points where Tessera last put it.
    static var ownsLink: Bool {
        guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path) else { return false }
        return destination == UserDefaults.standard.string(forKey: ownedTargetKey)
    }

    /// A link that targets some build's bundled CLI. Each dev build lives in its own folder and old
    /// ones get deleted, so the target may be another (or a missing) Tessera.app.
    static func isTesseraLink(destination: String) -> Bool {
        destination.hasSuffix("/Tessera.app/Contents/Helpers/tessera")
    }

    /// At launch: a link Tessera wrote that now targets another build (moved, rebuilt elsewhere or
    /// deleted) is repointed at this one. A link pointing here already is adopted (covers links made
    /// before ownership was recorded). Temporary disk images and App Translocation mounts are skipped.
    static func repairIfStale() -> Result<URL, Error>? {
        let path = bundledURL.path
        guard !path.hasPrefix("/Volumes/"), !path.contains("/AppTranslocation/") else { return nil }
        if isInstalled {
            UserDefaults.standard.set(path, forKey: ownedTargetKey)
            return nil
        }
        guard ownsLink else { return nil }
        return install(onlyOwned: true)
    }

    /// True when `~/.local/bin` appears on `PATH` or in the user's common shell startup files.
    nonisolated static var isLinkFolderConfiguredInShell: Bool {
        func normalize(_ value: String) -> String {
            var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
            return trimmed
        }
        let folder = normalize(linkURL.deletingLastPathComponent().path(percentEncoded: false))
        let pathEntries = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { normalize(String($0)) }
        if pathEntries.contains(folder) || pathEntries.contains("~/.local/bin") { return true }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let profiles = [".zshrc", ".zprofile", ".bashrc", ".bash_profile", ".profile", ".config/fish/config.fish"]
        return profiles.contains { relative in
            guard let text = try? String(contentsOf: home.appendingPathComponent(relative), encoding: .utf8) else { return false }
            return text.split(whereSeparator: \.isNewline).contains { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return !trimmed.isEmpty && !trimmed.hasPrefix("#") && trimmed.contains(".local/bin")
            }
        }
    }

    /// Removes the symlink only if Tessera created or owns it; never deletes a user-managed file.
    static func uninstall() -> Result<Void, Error> {
        let fm = FileManager.default
        let link = linkURL
        guard let destination = try? fm.destinationOfSymbolicLink(atPath: link.path) else {
            UserDefaults.standard.removeObject(forKey: ownedTargetKey)
            return .success(())
        }
        guard destination == bundledURL.path || destination == UserDefaults.standard.string(forKey: ownedTargetKey) else {
            return .failure(InstallError.occupied(link))
        }
        do {
            try updateLink(at: link, expected: destination, target: nil)
            UserDefaults.standard.removeObject(forKey: ownedTargetKey)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    /// Creates (or repoints) the symlink. Replaces only a link Tessera owns or one that targets a
    /// Tessera build (an explicit Install may retarget those); never a file or link the user put there.
    static func install() -> Result<URL, Error> { install(onlyOwned: false) }

    private static func install(onlyOwned: Bool) -> Result<URL, Error> {
        let fm = FileManager.default
        let link = linkURL
        guard fm.isExecutableFile(atPath: bundledURL.path) else { return .failure(InstallError.missingBinary(bundledURL)) }
        do {
            let folder = link.deletingLastPathComponent()
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = try? fm.destinationOfSymbolicLink(atPath: link.path)
            if let destination, destination != UserDefaults.standard.string(forKey: ownedTargetKey),
               onlyOwned || !isTesseraLink(destination: destination) {
                return .failure(InstallError.occupied(link))
            }
            try updateLink(at: link, expected: destination, target: bundledURL)
            UserDefaults.standard.set(bundledURL.path, forKey: ownedTargetKey)
            return .success(link)
        } catch {
            return .failure(error)
        }
    }

    /// symlink never replaces an existing entry. For a retarget or uninstall, move the old entry
    /// aside first and validate what actually moved. Rollback must also leave any new occupant alone.
    static func updateLink(at link: URL, expected: String?, target: URL?) throws {
        func create() throws {
            guard let target else { return }
            guard symlink(target.path, link.path) == 0 else {
                let code = errno
                if code == EEXIST { throw InstallError.occupied(link) }
                throw POSIXError(.init(rawValue: code) ?? .EIO)
            }
        }
        guard let expected else { return try create() }
        let folder = link.deletingLastPathComponent().appendingPathComponent(".tessera-\(UUID().uuidString)")
        guard mkdir(folder.path, 0o700) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { _ = rmdir(folder.path) }
        let saved = folder.appendingPathComponent(link.lastPathComponent)
        guard renamex_np(link.path, saved.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        do {
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: saved.path)) == expected else {
                throw InstallError.occupied(link)
            }
            try create()
        } catch {
            guard renamex_np(saved.path, link.path, UInt32(RENAME_EXCL)) == 0 else { throw InstallError.retained(saved) }
            throw error
        }
        guard unlink(saved.path) == 0 else { throw InstallError.retained(saved) }
    }
}
