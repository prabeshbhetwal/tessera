import Foundation
import Testing
@testable import TesseraCore

/// A v1 file predates help, so its migration and repair must patch the raw JSON rather than rewrite it typed.
@Suite struct SettingsV1PreHelpTests {
    @Test func v1RepairKeepsForeignKeysAndExactBackups() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "settings-beta34", withExtension: "json", subdirectory: "Fixtures"))
        var input = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [String: Any])
        input["schemaVersion"] = 1
        for key in ["help", "searchUsesAppleIntelligence", "splitGapPlacement", "splitNewWindowScope"] { input[key] = nil }
        input["defaultGap"] = 48 // hand-edited above the 40-point limit
        input["futureFeature"] = ["enabled": true]
        var ring = try #require(input["ring"] as? [String: Any])
        ring["futureRing"] = "retained"
        input["ring"] = ring
        var hotkeys = try #require(input["hotkeys"] as? [[String: Any]])
        hotkeys.removeAll { $0["id"] as? String == "explain" }
        hotkeys[0]["futureBinding"] = "kept"
        input["hotkeys"] = hotkeys
        let original = try JSONSerialization.data(withJSONObject: input, options: .sortedKeys)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("settings.json")
        try original.write(to: file)

        let result = await SettingsStore(fileURL: file).load()
        #expect(result.saveRefusal == nil && result.recoveredFrom == nil)
        #expect(result.repairs.count == 1 && result.settings.defaultGap == SettingsValidation.maxSpacing)
        #expect(result.settings.hotkeys.filter { $0.id == "explain" }.count == 1)
        #expect(try Data(contentsOf: #require(result.repairBackup)) == original)
        #expect(try Data(contentsOf: folder.appendingPathComponent("settings.v1-backup.json")) == original)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(!names.contains("settings.pre-help-backup.json"))

        let bytes = try Data(contentsOf: file)
        let output = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(output["schemaVersion"] as? Int == SettingsValidation.currentSchemaVersion)
        #expect(output["futureFeature"] as? [String: Bool] == ["enabled": true])
        #expect((output["ring"] as? [String: Any])?["futureRing"] as? String == "retained")
        #expect((output["hotkeys"] as? [[String: Any]])?.first?["futureBinding"] as? String == "kept")
        let saved = try JSONDecoder().decode(TesseraSettings.self, from: bytes)
        #expect(saved == result.settings)
        try SettingsValidation.validate(saved)

        // The next launch finds a clean v2 file: nothing to migrate, repair or back up again.
        let second = await SettingsStore(fileURL: file).load()
        #expect(second.settings == result.settings && second.repairs.isEmpty && second.repairBackup == nil)
        #expect(try Data(contentsOf: file) == bytes)
    }

    /// A clean M1 file: schema 1, none of the keys added since, nothing to repair. Its exact copy is the v1 backup,
    /// so the help upgrade must not make a second one (the `migratedFrom` guard).
    @Test func cleanV1UpgradeMakesOnlyTheV1Backup() async throws {
        var object = try Self.encoded(Self.userSettings())
        for key in Self.addedSinceV1 { object[key] = nil }
        object["schemaVersion"] = 1
        object["futureFeature"] = ["enabled": true]
        let original = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        let (folder, file) = try Self.write(original)
        defer { try? FileManager.default.removeItem(at: folder) }

        let result = await SettingsStore(fileURL: file).load()
        #expect(result.saveRefusal == nil && result.repairs.isEmpty && result.repairBackup == nil)
        #expect(result.settings.defaultGap == 12 && result.settings.excludedBundleIDs == ["com.apple.Terminal"])
        #expect(result.settings.hotkeys.contains { $0.id == "explain" })
        #expect(result.settings.searchUsesAppleIntelligence == false)
        #expect(try Data(contentsOf: folder.appendingPathComponent("settings.v1-backup.json")) == original)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(Set(names) == ["settings.json", "settings.v1-backup.json"])

        let bytes = try Data(contentsOf: file)
        let output = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(output["schemaVersion"] as? Int == SettingsValidation.currentSchemaVersion)
        #expect(output["futureFeature"] as? [String: Bool] == ["enabled": true])
        try SettingsValidation.validate(JSONDecoder().decode(TesseraSettings.self, from: bytes))

        let second = await SettingsStore(fileURL: file).load()
        #expect(second.settings == result.settings && second.repairs.isEmpty && second.repairBackup == nil)
        #expect(try Data(contentsOf: file) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
    }

    /// The contrast: a clean pre-help v2 file has no v1 backup, so the upgrade keeps its own exact copy.
    @Test func cleanPreHelpV2KeepsAnExactPreHelpBackup() async throws {
        var object = try Self.encoded(Self.userSettings())
        object["help"] = nil
        let original = try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
        let (folder, file) = try Self.write(original)
        defer { try? FileManager.default.removeItem(at: folder) }

        let result = await SettingsStore(fileURL: file).load()
        #expect(result.saveRefusal == nil && result.repairs.isEmpty)
        #expect(try Data(contentsOf: folder.appendingPathComponent("settings.pre-help-backup.json")) == original)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("settings.v1-backup.json").path))
    }

    /// Apple Intelligence search is opt-in: missing means off, and a stored choice is kept either way.
    @Test func appleIntelligenceSearchDefaultsOffAndKeepsStoredChoice() throws {
        #expect(TesseraSettings.defaults.searchUsesAppleIntelligence == false)
        var object = try Self.encoded(.defaults)
        object["searchUsesAppleIntelligence"] = nil
        let missing = try JSONSerialization.data(withJSONObject: object)
        #expect(try SettingsStore.decode(missing).settings.searchUsesAppleIntelligence == false)
        for stored in [true, false] {
            object["searchUsesAppleIntelligence"] = stored
            let data = try JSONSerialization.data(withJSONObject: object)
            #expect(try SettingsStore.decode(data).settings.searchUsesAppleIntelligence == stored)
        }
    }

    /// Keys an M1 build never wrote.
    private static let addedSinceV1 = ["hotkeys", "cycles", "ringKeyNavigation", "announceSelection", "help",
                                       "searchUsesAppleIntelligence", "splitGapPlacement", "splitNewWindowScope"]

    private static func userSettings() -> TesseraSettings {
        var s = TesseraSettings.defaults
        s.defaultGap = 12
        s.excludedBundleIDs = ["com.apple.Terminal"]
        s.displayOverrides["1-2-3"] = DisplayProfile(columns: 4, gap: 6, padding: 10, isUserOverride: true)
        return s
    }

    private static func encoded(_ settings: TesseraSettings) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
    }

    private static func write(_ data: Data) throws -> (folder: URL, file: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("settings.json")
        try data.write(to: file)
        return (folder, file)
    }
}
