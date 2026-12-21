import Darwin
import Foundation

/// Loads, saves, exports and imports `settings.json` (spec §6.4, §7).
///
/// Data-loss rule: a file that cannot be used is moved aside or copied first, never overwritten or deleted.
/// Not for hot paths; callers keep their own in-memory copy.
public actor SettingsStore {
    private let fileURL: URL
    private let now: @Sendable () -> Date
    private static let maxFileBytes = 16 * 1024 * 1024
    private static let maxRollingBackups = 10
    /// Set by `load()` when the file on disk must survive this session; `save` then refuses.
    private var saveRefusal: SaveRefusal?

    /// `now` is only used to name quarantined files and repair copies; it is injectable for tests.
    public init(fileURL: URL, now: @escaping @Sendable () -> Date = Date.init) {
        self.fileURL = fileURL
        self.now = now
    }

    /// Missing file gives defaults. A v1 file is migrated (M2 spec §7): the original bytes are copied to
    /// `settings.v1-backup.json` (never overwriting an existing backup; a numbered name is used instead),
    /// then v2 is saved. A pre-help v2 file (missing `"help"`) is similarly backed up to
    /// `settings.pre-help-backup.json` before persisting the once-only help/explain upgrade with unknown
    /// keys preserved. Keys a file lacks take their default values (see `SettingsMigration`).
    ///
    /// A value this build can't read or that is out of range is repaired on its own (see `decode`); the original
    /// bytes are first copied to `settings.pre-repair-<yyyyMMdd-HHmmss>.json` (UTC), then the repaired settings are
    /// written to the file so the next launch finds nothing to repair. A file that is not a settings
    /// object at all is moved to `settings.corrupt-<stamp>.json` and gives defaults. A newer schema, a read
    /// error, or a bad file that could not be moved or copied gives defaults and leaves the file as it is, and
    /// `save` refuses for the session (`LoadResult.saveRefusal`) so nothing is lost.
    public func load() -> LoadResult {
        saveRefusal = nil
        let original: Data
        do {
            original = try Self.read(fileURL)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)
                && !Self.pathExists(fileURL) {
            return LoadResult(settings: .defaults, recoveredFrom: nil)
        } catch {
            return refuse(.unreadable)
        }
        let decoded: DecodedPayload
        do {
            decoded = try Self.decodeInternal(original)
        } catch let DecodeFailure.newerSchema(version) {
            return refuse(.newerSchema(version))
        } catch {
            let moved = setAside()
            if moved == nil { saveRefusal = .notSetAside }
            return LoadResult(settings: .defaults, recoveredFrom: moved, saveRefusal: saveRefusal)
        }
        var repairBackup: URL?
        if !decoded.repairs.isEmpty {
            repairBackup = copyOriginal(original, as: "settings.pre-repair-\(Self.timestamp(now()))")
            if repairBackup == nil { saveRefusal = .noRepairBackup }
            else { Self.pruneBackups(in: fileURL.deletingLastPathComponent(), prefix: "settings.pre-repair-") }
        }
        // Successful repairs are written back only after their originals are backed up.
        if saveRefusal == nil, decoded.migratedFrom != nil, copyOriginal(original, as: "settings.v1-backup") == nil {
            saveRefusal = .noMigrationBackup
        }
        if saveRefusal == nil, decoded.migratedFrom != nil || repairBackup != nil {
            do {
                try Self.write(decoded.settings, to: fileURL, createFolder: false)
            } catch {
                saveRefusal = .couldNotWriteUpgrade
            }
        } else if saveRefusal == nil, let upgrade = decoded.preHelpUpgrade {
            // Persist the once-only help/explain upgrade after backing up the original bytes,
            // patching the migrated raw JSON so unknown keys are preserved.
            if copyOriginal(original, as: "settings.pre-help-backup") == nil {
                saveRefusal = .noMigrationBackup
            } else {
                do {
                    let upgraded = try Self.preHelpUpgradeData(from: upgrade)
                    try Self.writeData(upgraded, to: fileURL, createFolder: false)
                } catch {
                    saveRefusal = .couldNotWriteUpgrade
                }
            }
        }
        return LoadResult(settings: decoded.settings, recoveredFrom: nil, repairs: decoded.repairs,
                          repairBackup: repairBackup, saveRefusal: saveRefusal)
    }

    /// The one path from file bytes to usable settings: migrate, decode, repair, validate. `repairs` names each
    /// value reset or item dropped on the way (see `LenientSettingsDecoder` and `SettingsValidation.repair`).
    /// Throws `SettingsError.invalid` with a message safe to show. Used by `load`, `importSettings` and the UI.
    public static func decode(_ data: Data) throws -> (settings: TesseraSettings, migratedFrom: Int?, repairs: [String]) {
        do {
            let decoded = try decodeInternal(data)
            return (decoded.settings, decoded.migratedFrom, decoded.repairs)
        } catch DecodeFailure.newerSchema {
            throw SettingsError.invalid("These settings were saved by a newer version of Tessera.")
        }
    }

    private enum DecodeFailure: Error {
        case newerSchema(Int)
    }

    private struct PreHelpUpgrade {
        let migratedData: Data
        let addedExplainHotkey: HotkeyBinding?
    }

    private struct DecodedPayload {
        let settings: TesseraSettings
        let migratedFrom: Int?
        let repairs: [String]
        let preHelpUpgrade: PreHelpUpgrade?
    }

    private static func decodeInternal(_ data: Data) throws -> DecodedPayload {
        try checkSize(Int64(data.count))
        let current = SettingsValidation.currentSchemaVersion
        // Fast path: a complete, well-typed v2 file decodes in a single JSONDecoder pass.
        // Because `TesseraSettings.help` is non-optional, a successful decode guarantees `"help"` is present.
        if let direct = try? JSONDecoder().decode(TesseraSettings.self, from: data) {
            if direct.schemaVersion > current {
                throw DecodeFailure.newerSchema(direct.schemaVersion)
            }
            if direct.schemaVersion == current {
                let repaired = SettingsValidation.repair(direct)
                try SettingsValidation.validate(repaired.settings)
                return DecodedPayload(settings: repaired.settings, migratedFrom: nil,
                                      repairs: repaired.repairs, preHelpUpgrade: nil)
            }
            guard direct.schemaVersion >= 1 else {
                throw SettingsError.invalid("Not a valid Tessera settings file.")
            }
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SettingsError.invalid("Not a valid Tessera settings file.")
        }
        // Without a version this build reads there is nothing to repair towards: the file is not usable.
        let version = object["schemaVersion"] as? Int ?? 0
        if version > current {
            throw DecodeFailure.newerSchema(version)
        }
        guard version >= 1 else { throw SettingsError.invalid("Not a valid Tessera settings file.") }
        // A file with no "help" key predates help settings: offer it the ⌃⌥/ default once.
        let predatesHelp = object["help"] == nil
        let migration = try SettingsMigration.migrate(object: object, originalData: data)
        let decoded = try LenientSettingsDecoder.decode(migration.data)
        let repaired = SettingsValidation.repair(decoded.settings)
        try SettingsValidation.validate(repaired.settings)
        let settings = predatesHelp ? HelpDefaults.offeringExplainHotkey(repaired.settings) : repaired.settings
        let allRepairs = decoded.repairs + repaired.repairs
        let preHelpUpgrade: PreHelpUpgrade?
        if predatesHelp, migration.migratedFrom == nil, allRepairs.isEmpty {
            let addedExplain = settings.hotkeys.count > repaired.settings.hotkeys.count ? settings.hotkeys.last : nil
            preHelpUpgrade = PreHelpUpgrade(migratedData: migration.data, addedExplainHotkey: addedExplain)
        } else {
            preHelpUpgrade = nil
        }
        return DecodedPayload(settings: settings, migratedFrom: migration.migratedFrom,
                              repairs: allRepairs, preHelpUpgrade: preHelpUpgrade)
    }

    /// Atomic write; creates the folder if needed. Invalid settings are refused so a bad value can
    /// never turn the next launch into a recovery.
    /// Throws `SaveRefusal` without writing when `load()` found a file this session must not overwrite.
    public func save(_ s: TesseraSettings) throws {
        try Task.checkCancellation()
        if let saveRefusal { throw saveRefusal }
        try SettingsValidation.validate(s)
        try Self.write(s, to: fileURL, createFolder: true)
    }

    /// Saves a backup before committing an explicit replacement. Use `previous` to include unsaved user edits.
    public func replace(with settings: TesseraSettings, previous: TesseraSettings? = nil) throws {
        try Task.checkCancellation()
        if let saveRefusal { throw saveRefusal }
        try SettingsValidation.validate(settings)
        let replacement = try Self.encode(settings)
        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original: Data?
        do {
            if let previous { original = try Self.encode(previous) }
            else { original = try Self.read(fileURL) }
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)
                && !Self.pathExists(fileURL) {
            original = nil
        }
        if let original {
            let backup = folder.appendingPathComponent("settings.before-import-\(UUID().uuidString).json")
            try original.write(to: backup, options: .withoutOverwriting)
            Self.pruneBackups(in: folder, prefix: "settings.before-import-")
        }
        try replacement.write(to: fileURL, options: .atomic)
    }

    public func export(_ s: TesseraSettings, to url: URL, securityScoped: Bool = false) throws {
        let scoped = securityScoped && url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard url.standardizedFileURL.resolvingSymlinksInPath() != fileURL.standardizedFileURL.resolvingSymlinksInPath(),
              !Self.sameFile(url, fileURL) else {
            throw SettingsError.invalid("Choose an export location outside Tessera’s live settings file.")
        }
        try SettingsValidation.validate(s)
        try Self.write(s, to: url, createFolder: false)
    }

    /// Validates before returning. Throws `.invalid(firstProblem)` and touches nothing on disk. `repairs` names what
    /// the import fixed on the way (see `decode`), so the caller can tell the person.
    public func importSettings(from url: URL, securityScoped: Bool = false) throws -> (settings: TesseraSettings, repairs: [String]) {
        let scoped = securityScoped && url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        let data: Data
        do {
            data = try Self.read(url)
        } catch SettingsError.invalid(let problem) {
            throw SettingsError.invalid("\(name): \(problem)")
        } catch {
            throw SettingsError.invalid(Self.readErrorMessage(for: error, fileName: name))
        }
        do {
            let decoded = try Self.decode(data)
            return (decoded.settings, decoded.repairs)
        } catch SettingsError.invalid(let problem) {
            throw SettingsError.invalid("\(name): \(problem)")
        }
    }

    // MARK: Private

    private static func pathExists(_ url: URL) -> Bool {
        var status = stat()
        return lstat(url.path, &status) == 0
    }

    private static func sameFile(_ first: URL, _ second: URL) -> Bool {
        var a = stat(), b = stat()
        guard stat(first.path, &a) == 0, stat(second.path, &b) == 0 else { return false }
        return a.st_dev == b.st_dev && a.st_ino == b.st_ino
    }

    /// Bound the descriptor read and check its type after open so alternate file types never block settings I/O.
    private static func read(_ url: URL) throws -> Data {
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var status = stat()
        guard fstat(descriptor, &status) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard status.st_mode & S_IFMT == S_IFREG else { throw SettingsError.invalid("Choose a regular settings file.") }
        try checkSize(status.st_size)
        var data = Data()
        if status.st_size > 0 {
            data.reserveCapacity(Int(status.st_size))
        }
        while let chunk = try file.read(upToCount: min(64 * 1024, maxFileBytes + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
            try checkSize(Int64(data.count))
        }
        return data
    }

    private static func checkSize(_ bytes: Int64) throws {
        guard bytes <= maxFileBytes else { throw SettingsError.invalid("Settings files can be at most 16 MB.") }
    }

    private static func encode(_ settings: TesseraSettings) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(settings)
        try checkSize(Int64(data.count))
        return data
    }

    private static func preHelpUpgradeData(from upgrade: PreHelpUpgrade) throws -> Data {
        let data: Data
        if let added = upgrade.addedExplainHotkey {
            guard var root = try JSONSerialization.jsonObject(with: upgrade.migratedData) as? [String: Any],
                  var hotkeys = root["hotkeys"] as? [Any] else {
                throw SettingsError.invalid("Couldn’t prepare upgraded settings file.")
            }
            let encoded = try JSONEncoder().encode(added)
            let bindingObject = try JSONSerialization.jsonObject(with: encoded)
            hotkeys.append(bindingObject)
            root["hotkeys"] = hotkeys
            data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        } else {
            data = upgrade.migratedData
        }
        try checkSize(Int64(data.count))
        return data
    }

    private static func write(_ s: TesseraSettings, to url: URL, createFolder: Bool) throws {
        try writeData(encode(s), to: url, createFolder: createFolder)
    }

    private static func writeData(_ data: Data, to url: URL, createFolder: Bool) throws {
        try checkSize(Int64(data.count))
        if createFolder {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
        }
        try data.write(to: url, options: .atomic)
    }

    private func refuse(_ reason: SaveRefusal) -> LoadResult {
        saveRefusal = reason
        return LoadResult(settings: .defaults, recoveredFrom: nil, saveRefusal: reason)
    }

    /// Copies `original` next to the settings file as `<name>.json`, or `<name>-1.json` and so on when taken.
    /// Never overwrites. Nil when no copy could be written.
    private func copyOriginal(_ original: Data, as name: String) -> URL? {
        guard let destination = freeName(name) else { return nil }
        return (try? original.write(to: destination, options: .withoutOverwriting)) != nil ? destination : nil
    }

    /// Moves the unusable file to `settings.corrupt-<stamp>.json`. Nil when it could not be moved, so the caller
    /// never reports a path as preserved that isn't.
    private func setAside() -> URL? {
        guard let destination = freeName("settings.corrupt-\(Self.timestamp(now()))") else { return nil }
        return (try? FileManager.default.moveItem(at: fileURL, to: destination)) != nil ? destination : nil
    }

    /// The first unused of `<name>.json`, `<name>-1.json` … `<name>-99.json` beside the settings file. A numeric
    /// suffix keeps two copies made in the same second from clobbering each other.
    private func freeName(_ name: String) -> URL? {
        let folder = fileURL.deletingLastPathComponent()
        return (0..<100).lazy
            .map { folder.appendingPathComponent("\(name)\($0 == 0 ? "" : "-\($0)").json") }
            .first { !Self.pathExists($0) }
    }

    private static func readErrorMessage(for error: Error, fileName: String) -> String {
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            switch Int32(nsError.code) {
            case ENOENT: return "\(fileName) wasn’t found."
            case EACCES, EPERM: return "\(fileName) couldn’t be opened because macOS denied access."
            case EISDIR: return "\(fileName) is a folder. Choose a JSON settings file."
            default: break
            }
        }
        return "\(fileName) couldn’t be read. Check that the file is readable and try again."
    }

    /// Keeps only the newest `maxRollingBackups` rolling backups matching `prefix` (never touches `v1-backup` or `corrupt`).
    private static func pruneBackups(in folder: URL, prefix: String) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: [.skipsHiddenFiles]) else { return }
        let matching = urls.filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "json" }
        guard matching.count > maxRollingBackups else { return }
        let stamped = matching.map { url -> (url: URL, modified: Date) in
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return (url, modified)
        }
        let ordered = stamped.sorted { a, b in
            if a.modified != b.modified { return a.modified > b.modified }
            return a.url.lastPathComponent > b.url.lastPathComponent
        }
        for stale in ordered.dropFirst(maxRollingBackups) {
            try? fm.removeItem(at: stale.url)
        }
    }

    private static func timestamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d%02d%02d-%02d%02d%02d",
                      c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }
}
