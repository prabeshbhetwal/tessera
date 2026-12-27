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
}
