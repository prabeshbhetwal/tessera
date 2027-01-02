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
    private var readBaseline = false
    private var liveBytes: Data?
    private var document: Document?
    private var conflictCopy: (source: RecoverySource, saved: Data, url: URL)?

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
        readBaseline = true
        liveBytes = nil
        document = nil
        conflictCopy = nil
        let original: Data
        do {
            guard let bytes = try Self.readIfPresent(fileURL) else {
                return LoadResult(settings: .defaults, recoveredFrom: nil, foundNoFile: true)
            }
            original = bytes
            liveBytes = bytes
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
            if moved == nil { saveRefusal = .notSetAside } else { liveBytes = nil }
            return LoadResult(settings: .defaults, recoveredFrom: moved, saveRefusal: saveRefusal)
        }
        document = decoded.document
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
        if saveRefusal == nil, decoded.predatesHelp, repairBackup == nil, decoded.migratedFrom == nil,
           copyOriginal(original, as: "settings.pre-help-backup") == nil {
            saveRefusal = .noMigrationBackup
        }
        if saveRefusal == nil, decoded.predatesHelp || decoded.migratedFrom != nil || repairBackup != nil {
            do {
                try commit(decoded.document)
            } catch {
                saveRefusal = .couldNotWriteUpgrade
            }
        }
        return LoadResult(settings: decoded.document.settings, recoveredFrom: nil, repairs: decoded.repairs,
                          repairBackup: repairBackup, saveRefusal: saveRefusal)
    }

    /// The one path from file bytes to usable settings: migrate, decode, repair, validate. `repairs` names each
    /// value reset or item dropped on the way (see `LenientSettingsDecoder` and `SettingsValidation.repair`).
    /// Throws `SettingsError.invalid` with a message safe to show. Used by `load`, `importSettings` and the UI.
    public static func decode(_ data: Data) throws -> (settings: TesseraSettings, migratedFrom: Int?, repairs: [String]) {
        do {
            let decoded = try decodeInternal(data)
            return (decoded.document.settings, decoded.migratedFrom, decoded.repairs)
        } catch DecodeFailure.newerSchema {
            throw SettingsError.invalid("These settings were saved by a newer version of Tessera.")
        }
    }

    private enum DecodeFailure: Error {
        case newerSchema(Int)
    }

    fileprivate struct Document: Sendable {
        let settings: TesseraSettings
        let data: Data

        func encoding(_ edited: TesseraSettings) throws -> Document {
            guard edited != settings else { return self }
            let bytes = try SettingsJSONPatch.applying(edited, to: data, before: settings)
            try SettingsStore.checkSize(Int64(bytes.count))
            return Document(settings: edited, data: bytes)
        }
    }

    private struct DecodedPayload {
        let document: Document
        let migratedFrom: Int?
        let repairs: [String]
        let predatesHelp: Bool
    }

    public struct ReviewedImport: Sendable {
        fileprivate let document: Document
        public var settings: TesseraSettings { document.settings }
        public let repairs: [String]
    }

    public struct ExternalChange: LocalizedError, Sendable {
        public let recovery: URL?
        public static let title = "Settings file changed outside Tessera"

        public var errorDescription: String? {
            if let recovery {
                return "Tessera kept the settings file on disk and saved your edits as “\(recovery.lastPathComponent)” in Tessera’s settings folder."
            }
            return "The settings file changed outside Tessera. Tessera kept that file."
        }
    }

    private struct DiskChanged: Error {
        let outside: Data?
    }

    private struct DiskUnreadable: Error {
        let problem: SettingsError
    }

    private enum RecoverySource: Equatable {
        case changed(Data?)
        case unreadable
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
                return try prepare(direct, data: data, migratedFrom: nil, predatesHelp: false, predatesRedo: false)
            }
            guard direct.schemaVersion >= 1 else {
                throw SettingsError.invalid("Not a valid Tessera settings file.")
            }
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SettingsError.invalid("Not a valid Tessera settings file.")
        }
        // Without a version this build reads there is nothing to repair towards: the file is not usable.
        let version = SettingsMigration.schemaVersion(in: object) ?? 0
        if version > current {
            throw DecodeFailure.newerSchema(version)
        }
        guard version >= 1 else { throw SettingsError.invalid("Not a valid Tessera settings file.") }
        // A file with no "help" key predates help settings: offer it the ⌃⌥/ default once.
        let predatesHelp = object["help"] == nil
        // The same for ⌃⌥⇧Z. Nothing is written for it: the offer only stops once a save adds the menu item's key, and
        // deleting the shortcut is such a save. A damaged section can't say how old the file is, so it gets no offer.
        let menuItems = object["menuBarItems"]
        let predatesRedo = menuItems == nil || (menuItems as? [String: Any]).map { $0["redo"] == nil } == true
        let migration = try SettingsMigration.migrate(object: object, originalData: data)
        let decoded = try LenientSettingsDecoder.decode(migration.data)
        let cleanData = try decoded.repairedJSON.map {
            try JSONSerialization.data(withJSONObject: $0, options: [.prettyPrinted, .sortedKeys])
        } ?? migration.data
        return try prepare(decoded.settings, data: cleanData, migratedFrom: migration.migratedFrom,
                           predatesHelp: predatesHelp, predatesRedo: predatesRedo, decodeRepairs: decoded.repairs)
    }

    private static func prepare(_ before: TesseraSettings, data: Data, migratedFrom: Int?, predatesHelp: Bool,
                                predatesRedo: Bool, decodeRepairs: [String] = []) throws -> DecodedPayload {
        var retainedArrayIndices: [String: [Int]] = [:]
        let repaired = SettingsValidation.repair(before, retainedArrayIndices: &retainedArrayIndices)
        var settings = predatesHelp ? HelpDefaults.offeringExplainHotkey(repaired.settings) : repaired.settings
        if predatesRedo { settings = RedoDefaults.offeringHotkey(settings) }
        try SettingsValidation.validate(settings)
        let bytes = if predatesHelp || settings != before {
            try SettingsJSONPatch.applying(settings, to: data, before: before,
                                           repairing: true, retainedArrayIndices: retainedArrayIndices)
        } else {
            data
        }
        try checkSize(Int64(bytes.count))
        return DecodedPayload(document: Document(settings: settings, data: bytes), migratedFrom: migratedFrom,
                              repairs: decodeRepairs + repaired.repairs, predatesHelp: predatesHelp)
    }

    /// Validate and save the current edits without overwriting a file that changed since this store last saw it.
    public func save(_ s: TesseraSettings) throws {
        try Task.checkCancellation()
        if let saveRefusal { throw saveRefusal }
        try SettingsValidation.validate(s)
        try establishBaseline()
        let edited = try encodeEdits(s)
        do {
            try commit(edited)
        } catch let conflict as DiskChanged {
            try Task.checkCancellation()
            throw ExternalChange(recovery: preserveConflict(edited.data, source: .changed(conflict.outside)))
        } catch let unreadable as DiskUnreadable {
            try Task.checkCancellation()
            guard let copy = preserveConflict(edited.data, source: .unreadable) else { throw unreadable.problem }
            throw SettingsError.invalid(
                "\(unreadable.problem.localizedDescription) Saved a recovery copy as “\(copy.lastPathComponent)” in Tessera’s settings folder."
            )
        }
    }

    /// Explicit replacement keeps the on-disk bytes and, separately, any edits waiting to be saved.
    public func replace(with settings: TesseraSettings, previous: TesseraSettings? = nil) throws {
        try replace(Self.newDocument(settings), previous: previous)
    }

    public func replace(with reviewed: ReviewedImport, launchAtLogin: Bool, previous: TesseraSettings) throws
        -> TesseraSettings {
        var settings = reviewed.settings
        settings.launchAtLogin = launchAtLogin
        try replace(reviewed.document.encoding(settings), previous: previous)
        return settings
    }

    private func replace(_ replacement: Document, previous: TesseraSettings?) throws {
        try Task.checkCancellation()
        if let saveRefusal { throw saveRefusal }
        try SettingsValidation.validate(replacement.settings)
        try establishBaseline()
        let pending = try previous.flatMap { current in
            current != document?.settings ? try encodeEdits(current).data : nil
        }
        do {
            try commit(replacement) {
                if let original = self.liveBytes ?? pending {
                    try self.backup(original, prefix: "settings.before-import-")
                }
                if self.liveBytes != nil, let pending {
                    try self.backup(pending, prefix: "settings.edits-before-import-")
                }
            }
        } catch is DiskChanged {
            throw ExternalChange(recovery: nil)
        } catch let unreadable as DiskUnreadable {
            throw unreadable.problem
        }
    }

    public func export(_ s: TesseraSettings, to url: URL, securityScoped: Bool = false) throws {
        let scoped = securityScoped && url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard !Self.refersToSamePath(url, fileURL), !Self.sameFile(url, fileURL) else {
            throw SettingsError.invalid("Choose an export location outside Tessera’s live settings file.")
        }
        try SettingsValidation.validate(s)
        try encodeEdits(s).data.write(to: url, options: .atomic)
    }

    /// Validates before returning. Throws `.invalid(firstProblem)` and touches nothing on disk. `repairs` names what
    /// the import fixed on the way (see `decode`), so the caller can tell the person.
    public func importSettings(from url: URL, securityScoped: Bool = false) throws -> ReviewedImport {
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
            let decoded = try Self.decodeInternal(data)
            return ReviewedImport(document: decoded.document, repairs: decoded.repairs)
        } catch DecodeFailure.newerSchema {
            throw SettingsError.invalid("\(name): These settings were saved by a newer version of Tessera.")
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

    /// Resolves symlinks including a dangling leaf symlink whose destination does not yet exist on disk.
    private static func refersToSamePath(_ first: URL, _ second: URL) -> Bool {
        canonicalPath(first) == canonicalPath(second)
    }

    private static func canonicalPath(_ url: URL) -> String {
        var current = url.standardizedFileURL
        let fm = FileManager.default
        for _ in 0..<16 {
            let resolvedParent = current.deletingLastPathComponent().resolvingSymlinksInPath()
            let candidate = resolvedParent.appendingPathComponent(current.lastPathComponent)
            guard let target = try? fm.destinationOfSymbolicLink(atPath: candidate.path) else {
                return candidate.resolvingSymlinksInPath().path
            }
            current = target.hasPrefix("/")
                ? URL(fileURLWithPath: target).standardizedFileURL
                : resolvedParent.appendingPathComponent(target).standardizedFileURL
        }
        return current.resolvingSymlinksInPath().path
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

    private static func newDocument(_ settings: TesseraSettings) throws -> Document {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(settings)
        try checkSize(Int64(data.count))
        return Document(settings: settings, data: data)
    }

    private func encodeEdits(_ edited: TesseraSettings) throws -> Document {
        try document?.encoding(edited) ?? Self.newDocument(edited)
    }

    // A store used directly to save or replace still takes a baseline before it can touch an existing file.
    private func establishBaseline() throws {
        guard !readBaseline else { return }
        let bytes = try Self.readIfPresent(fileURL)
        do {
            document = try bytes.map { try Self.decodeInternal($0).document }
        } catch DecodeFailure.newerSchema {
            throw SettingsError.invalid("These settings were saved by a newer version of Tessera.")
        }
        liveBytes = bytes
        readBaseline = true
    }

    private static func readIfPresent(_ url: URL) throws -> Data? {
        do {
            return try read(url)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)
                && !pathExists(url) {
            return nil
        }
    }

    private func requireMatchingLiveBytes(at url: URL) throws {
        let outside: Data?
        do {
            outside = try Self.readIfPresent(url)
        } catch let problem as SettingsError {
            throw DiskUnreadable(problem: problem)
        } catch {
            throw DiskUnreadable(problem: .invalid(Self.readErrorMessage(for: error, fileName: url.lastPathComponent)))
        }
        guard outside == liveBytes else { throw DiskChanged(outside: outside) }
    }

    private func commit(_ next: Document, beforeWrite: (() throws -> Void)? = nil) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordinationError: NSError?
        var written: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: fileURL, options: .forReplacing, error: &coordinationError) { url in
            written = Result {
                try Task.checkCancellation()
                if let beforeWrite {
                    try requireMatchingLiveBytes(at: url)
                    try beforeWrite()
                }
                try Task.checkCancellation()
                try requireMatchingLiveBytes(at: url)
                try Task.checkCancellation()
                try next.data.write(to: url, options: .atomic)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let written else { throw CocoaError(.fileWriteUnknown) }
        try written.get()
        liveBytes = next.data
        document = next
        conflictCopy = nil
    }

    private func preserveConflict(_ bytes: Data, source: RecoverySource) -> URL? {
        // Only replace the recovery file this session wrote, and only while it still holds our copy.
        if let copy = conflictCopy, copy.source == source, (try? Self.read(copy.url)) == copy.saved {
            if copy.saved != bytes {
                guard (try? bytes.write(to: copy.url, options: .atomic)) != nil else { return nil }
                conflictCopy = (source, bytes, copy.url)
            }
            return copy.url
        }
        let folder = fileURL.deletingLastPathComponent()
        let url = folder.appendingPathComponent("settings.unsaved-\(UUID().uuidString).json")
        guard (try? bytes.write(to: url, options: .withoutOverwriting)) != nil else { return nil }
        // This may be the only copy of an edit that never reached the live file. Keep it until the user removes it.
        conflictCopy = (source, bytes, url)
        return url
    }

    private func backup(_ bytes: Data, prefix: String) throws {
        let folder = fileURL.deletingLastPathComponent()
        try bytes.write(to: folder.appendingPathComponent("\(prefix)\(UUID().uuidString).json"), options: .withoutOverwriting)
        Self.pruneBackups(in: folder, prefix: prefix)
    }

    private func refuse(_ reason: SaveRefusal) -> LoadResult {
        saveRefusal = reason
        return LoadResult(settings: .defaults, recoveredFrom: nil, saveRefusal: reason)
    }

    /// Copies `original` next to the settings file as `<name>.json`, or `<name>-1.json` and so on when taken.
    /// Never overwrites. Nil when no copy could be written.
    private func copyOriginal(_ original: Data, as name: String) -> URL? {
        let folder = fileURL.deletingLastPathComponent()
        for suffix in 0..<100 {
            let destination = folder.appendingPathComponent("\(name)\(suffix == 0 ? "" : "-\(suffix)").json")
            guard !Self.pathExists(destination) else { continue }
            do {
                try original.write(to: destination, options: .withoutOverwriting)
                return destination
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
                continue
            } catch {
                return nil
            }
        }
        return nil
    }

    /// Moves the unusable file to `settings.corrupt-<stamp>.json`. Nil when it could not be moved, so the caller
    /// never reports a path as preserved that isn't.
    private func setAside() -> URL? {
        var coordinationError: NSError?
        var moved: URL?
        NSFileCoordinator().coordinate(writingItemAt: fileURL, options: .forMoving, error: &coordinationError) { url in
            guard (try? requireMatchingLiveBytes(at: url)) != nil else { return }
            let urlFolder = url.deletingLastPathComponent()
            let fileFolder = fileURL.deletingLastPathComponent()
            let folder = Self.refersToSamePath(urlFolder, fileFolder) ? fileFolder : urlFolder
            let base = "settings.corrupt-\(Self.timestamp(now()))"
            for suffix in 0..<100 {
                let destination = folder.appendingPathComponent("\(base)\(suffix == 0 ? "" : "-\(suffix)").json")
                guard !Self.pathExists(destination) else { continue }
                do {
                    try FileManager.default.moveItem(at: url, to: destination)
                    moved = destination
                    return
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    continue
                } catch {
                    return
                }
            }
        }
        return coordinationError == nil ? moved : nil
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
        let matching = urls.filter { url in
            guard url.lastPathComponent.hasPrefix(prefix), url.pathExtension == "json",
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink == false else { return false }
            let token = String(url.deletingPathExtension().lastPathComponent.dropFirst(prefix.count))
            if prefix == "settings.pre-repair-" {
                return token.range(of: #"^[0-9]{8}-[0-9]{6}(-[1-9][0-9]?)?$"#, options: .regularExpression) != nil
            }
            return UUID(uuidString: token)?.uuidString == token
        }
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
            // Unlike removeItem, unlink cannot recursively remove a folder swapped in after enumeration.
            _ = unlink(stale.url.path)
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
