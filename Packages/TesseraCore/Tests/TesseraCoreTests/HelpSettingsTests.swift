import Foundation
import Testing
@testable import TesseraCore

@Suite struct HelpSettingsTests {
    /// `.defaults` as a file written by a build that predates help: no `help` key, optionally no `explain` binding.
    private func decode(_ s: TesseraSettings, dropHelp: Bool, dropExplain: Bool = true) throws -> TesseraSettings {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as! [String: Any]
        if dropHelp { json.removeValue(forKey: "help") }
        if dropExplain {
            json["hotkeys"] = (json["hotkeys"] as! [[String: Any]]).filter { $0["id"] as? String != "explain" }
        }
        return try SettingsStore.decode(JSONSerialization.data(withJSONObject: json)).settings
    }

    @Test func oldFileWithoutHelpDecodesWithDefaults() throws {
        let s = try decode(.defaults, dropHelp: true, dropExplain: false)
        #expect(s.help.autoShow)
        #expect(s.help.seenMoments.isEmpty)
    }
    @Test func helpWithoutDimScreenDecodesAsTrue() throws {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(TesseraSettings.defaults)) as! [String: Any]
        var help = json["help"] as! [String: Any]
        help.removeValue(forKey: "dimScreen")
        help["autoShow"] = false
        json["help"] = help
        let s = try SettingsStore.decode(JSONSerialization.data(withJSONObject: json)).settings
        #expect(s.help.dimScreen)
        #expect(!s.help.autoShow)
    }
    @Test func upgradeFileGetsExplainWhenFree() throws {
        let s = try decode(.defaults, dropHelp: true)
        #expect(s.hotkeys.filter { $0.id == "explain" }.count == 1)
    }
    @Test func upgradeFileSkipsWhenChordTaken() throws {
        var s = TesseraSettings.defaults
        s.hotkeys.append(HotkeyBinding(id: "mine", hotkey: HelpDefaults.explainHotkey, command: .undo))
        #expect(!(try decode(s, dropHelp: true)).hotkeys.contains { $0.id == "explain" })
    }
    @Test func currentFileNeverReaddsDeletedExplain() throws {
        #expect(!(try decode(.defaults, dropHelp: false)).hotkeys.contains { $0.id == "explain" })
    }
    @Test func freshDefaultsHoldExplainOnce() {
        let out = HelpDefaults.offeringExplainHotkey(.defaults)
        #expect(out.hotkeys.filter { $0.id == "explain" }.count == 1)
    }

    @Test func loadPersistsPreHelpUpgradeOnceSoNextLaunchIsClean() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tessera-help-upgrade-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("settings.json")

        var initial = TesseraSettings.defaults
        initial.defaultGap = 15
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(initial)) as? [String: Any])
        json.removeValue(forKey: "help")
        json["hotkeys"] = (try #require(json["hotkeys"] as? [[String: Any]]))
            .filter { $0["id"] as? String != "explain" }
        let originalBytes = try JSONSerialization.data(withJSONObject: json)
        try originalBytes.write(to: file)

        let first = await SettingsStore(fileURL: file).load()
        #expect(first.recoveredFrom == nil && first.repairs.isEmpty && first.repairBackup == nil && first.saveRefusal == nil)
        #expect(first.settings.defaultGap == 15)
        #expect(first.settings.help == HelpSettings())
        #expect(first.settings.hotkeys.filter { $0.id == "explain" }.count == 1)
        let backup = dir.appendingPathComponent("settings.pre-help-backup.json")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
            == ["settings.json", "settings.pre-help-backup.json"])
        #expect(try Data(contentsOf: backup) == originalBytes)

        // The persisted file now contains `"help"` and decodes cleanly in one pass without re-migrating.
        let persisted = try JSONDecoder().decode(TesseraSettings.self, from: Data(contentsOf: file))
        #expect(persisted == first.settings)

        // Removing the explain hotkey afterwards stays removed on subsequent loads without adding another backup.
        var withoutExplain = persisted
        withoutExplain.hotkeys.removeAll { $0.id == "explain" }
        try await SettingsStore(fileURL: file).save(withoutExplain)
        let second = await SettingsStore(fileURL: file).load()
        #expect(!second.settings.hotkeys.contains { $0.id == "explain" })
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
            == ["settings.json", "settings.pre-help-backup.json"])
    }

    @Test func preHelpUpgradePreservesUnknownKeysAndHandlesBackupAndWriteFailures() async throws {
        func makePreHelpBytes() throws -> Data {
            var initial = TesseraSettings.defaults
            initial.defaultGap = 15
            var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(initial)) as? [String: Any])
            json.removeValue(forKey: "help")
            var hotkeys = try #require(json["hotkeys"] as? [[String: Any]])
                .filter { $0["id"] as? String != "explain" }
            if !hotkeys.isEmpty { hotkeys[0]["futureHotkeyTag"] = "keep-hotkey" }
            json["hotkeys"] = hotkeys
            var ring = try #require(json["ring"] as? [String: Any])
            ring["futureRingFlag"] = "vivid"
            json["ring"] = ring
            json["futureFeature"] = ["enabled": true, "version": 9] as [String: Any]
            return try JSONSerialization.data(withJSONObject: json)
        }

        // 1. Successful pre-help v2 upgrade backs up original and preserves root, nested, and item unknown keys.
        let okDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tessera-help-unknown-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: okDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: okDir) }
        let okFile = okDir.appendingPathComponent("settings.json")
        let original = try makePreHelpBytes()
        try original.write(to: okFile)

        let okResult = await SettingsStore(fileURL: okFile).load()
        #expect(okResult.saveRefusal == nil && okResult.repairs.isEmpty && okResult.recoveredFrom == nil)
        #expect(okResult.settings.hotkeys.filter { $0.id == "explain" }.count == 1)
        let backupFile = okDir.appendingPathComponent("settings.pre-help-backup.json")
        #expect(try Data(contentsOf: backupFile) == original)

        let upgradedObject = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: okFile)) as? [String: Any])
        #expect(upgradedObject["help"] != nil)
        let futureFeature = try #require(upgradedObject["futureFeature"] as? [String: Any])
        #expect(futureFeature["enabled"] as? Bool == true && futureFeature["version"] as? Int == 9)
        let upgradedRing = try #require(upgradedObject["ring"] as? [String: Any])
        #expect(upgradedRing["futureRingFlag"] as? String == "vivid")
        let upgradedHotkeys = try #require(upgradedObject["hotkeys"] as? [[String: Any]])
        #expect(upgradedHotkeys.first?["futureHotkeyTag"] as? String == "keep-hotkey")
        #expect(upgradedHotkeys.contains { $0["id"] as? String == "explain" })
        #expect(try JSONDecoder().decode(TesseraSettings.self, from: Data(contentsOf: okFile)) == okResult.settings)

        // 2. When backup cannot be created (read-only directory), load refuses to save with `.noMigrationBackup`
        //    and leaves the original file untouched.
        let roDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tessera-help-nobackup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roDir.path)
            try? FileManager.default.removeItem(at: roDir)
        }
        let roFile = roDir.appendingPathComponent("settings.json")
        try original.write(to: roFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roDir.path)

        let roStore = SettingsStore(fileURL: roFile)
        let roResult = await roStore.load()
        #expect(roResult.saveRefusal == .noMigrationBackup)
        #expect(roResult.settings.defaultGap == 15)
        await #expect(throws: SettingsStore.SaveRefusal.noMigrationBackup) {
            try await roStore.save(roResult.settings)
        }
        #expect(try Data(contentsOf: roFile) == original)

        // 3. When backup succeeds but writing the upgraded file fails (immutable settings.json),
        //    load keeps the backup, leaves original untouched, and sets `.couldNotWriteUpgrade`.
        let immDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tessera-help-nowrite-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: immDir, withIntermediateDirectories: true)
        let immFile = immDir.appendingPathComponent("settings.json")
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: immFile.path)
            try? FileManager.default.removeItem(at: immDir)
        }
        try original.write(to: immFile)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: immFile.path)

        let immStore = SettingsStore(fileURL: immFile)
        let immResult = await immStore.load()
        #expect(immResult.saveRefusal == .couldNotWriteUpgrade)
        #expect(immResult.notice?.title == "Settings couldn’t be upgraded")
        await #expect(throws: SettingsStore.SaveRefusal.couldNotWriteUpgrade) {
            try await immStore.save(immResult.settings)
        }
        #expect(try Data(contentsOf: immFile) == original)
        #expect(try Data(contentsOf: immDir.appendingPathComponent("settings.pre-help-backup.json")) == original)
    }

    @Test func preHelpRepairPreservesUnknownKeysAndRetainedArrayEntries() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("settings.json")
        var input = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(TesseraSettings.defaults)) as? [String: Any])
        input["help"] = nil
        input["futureFeature"] = ["enabled": true]
        input["defaultGap"] = -1
        var ring = try #require(input["ring"] as? [String: Any])
        ring["boundary"] = "unreadable"
        ring["futureRing"] = "retained"
        input["ring"] = ring
        var bindings = try #require(input["hotkeys"] as? [[String: Any]])
        bindings.removeAll { $0["id"] as? String == "explain" }
        bindings[0]["futureBinding"] = "first"
        var duplicate = bindings[0]
        duplicate["futureBinding"] = "discarded"
        bindings.insert(duplicate, at: 1)
        input["hotkeys"] = bindings
        let original = try JSONSerialization.data(withJSONObject: input)
        try original.write(to: file)
        let result = await SettingsStore(fileURL: file).load()
        #expect(result.saveRefusal == nil && result.repairs.count == 3)
        #expect(try Data(contentsOf: #require(result.repairBackup)) == original)
        let bytes = try Data(contentsOf: file)
        let output = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(output["futureFeature"] as? [String: Bool] == ["enabled": true])
        #expect((output["ring"] as? [String: Any])?["futureRing"] as? String == "retained")
        let saved = try #require(output["hotkeys"] as? [[String: Any]])
        #expect(saved.compactMap { $0["futureBinding"] as? String } == ["first"])
        #expect(saved.filter { $0["id"] as? String == "explain" }.count == 1)
        #expect(try JSONDecoder().decode(TesseraSettings.self, from: bytes) == result.settings)
        let again = await SettingsStore(fileURL: file).load()
        #expect(again.repairs.isEmpty && again.saveRefusal == nil)
        #expect(try Data(contentsOf: file) == bytes)
    }

}
