import Foundation
import Testing
import TesseraCore

@Suite struct SoloSettingsTests {
    private let display = DisplayID(vendor: 1, model: 2, serial: 3, uuid: nil).storageKey
    private let twin = DisplayID(vendor: 1, model: 2, serial: 3, uuid: "a", disambiguator: "uuid:a").storageKey
    private let transient = DisplayID(vendor: 1, model: 2, serial: 3, uuid: nil, disambiguator: "display:7").storageKey
    private let left = UnitRect(x: 0, y: 0, width: 0.5, height: 1)
    private let right = UnitRect(x: 0.5, y: 0, width: 0.5, height: 1)

    @Test func oldSettingsStayUnchangedAndPartialEntriesUseDefaults() throws {
        let data = try JSONEncoder().encode(TesseraSettings.defaults)
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(root["soloLayouts"] == nil)
        #expect(try JSONDecoder().decode(TesseraSettings.self, from: data).soloLayouts == nil)
        let old = try SettingsStore.decode(data)
        #expect(old.settings.soloLayouts == nil && old.settings.schemaVersion == 2)
        #expect(old.migratedFrom == nil && old.repairs.isEmpty)

        let partial = try SettingsStore.decode(settingsData([display: ["mode": "twoThirds"], twin: [:]]))
        var expected = SoloLayout()
        expected.mode = .twoThirds
        #expect(partial.settings.soloLayouts == [display: expected, twin: SoloLayout()])
        #expect(partial.repairs.isEmpty && partial.migratedFrom == nil)
    }

    @Test func roundTripWithFullSplitMemoryAndIndependentProfiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("settings.json")
        let export = folder.appendingPathComponent("export.json")
        let store = SettingsStore(fileURL: file)

        var settings = TesseraSettings.defaults
        settings.displayOverrides[display] = DisplayProfile(columns: 4, groupLayout: .defaults)
        settings.learnedSplits = (0..<SplitMemory.capacity).map { index in
            let name = "example.editor\(index)"
            return LearnedSplit(key: SplitKey(display: display, bundleIDs: [name, "example.browser"]),
                                slots: [Slot(bundleID: name, rect: left), Slot(bundleID: "example.browser", rect: right)],
                                updated: Date(timeIntervalSinceReferenceDate: Double(index)))
        }
        var layout = SoloLayout()
        layout.mode = .custom
        layout.learn = true
        layout.restoreOnOpen = true
        layout.custom = left
        layout.apps["example.editor"] = right
        layout.keepApps = ["example.browser", "example.chat"]
        settings.soloLayouts = [display: layout, twin: SoloLayout()]
        try await store.save(settings)
        let loaded = await SettingsStore(fileURL: file).load()
        #expect(loaded.settings == settings && loaded.repairs.isEmpty)
        #expect(loaded.settings.learnedSplits.count == 50)
        #expect(loaded.settings.displayOverrides[twin] == nil)
        try await store.export(loaded.settings, to: export)
        let imported = try await store.importSettings(from: export)
        #expect(imported.settings == settings && imported.repairs.isEmpty)

        var invalid = settings
        invalid.soloLayouts?[transient] = layout
        await #expect(throws: SettingsError.self) { try await store.save(invalid) }
        await #expect(throws: SettingsError.self) { try await store.export(invalid, to: export) }
        #expect(await store.load().settings == settings)
        #expect(try await store.importSettings(from: export).settings == settings)
    }

    @Test func invalidKeysAndFramesAreRejectedAndRepairedIndividually() throws {
        var settings = TesseraSettings.defaults
        var layout = SoloLayout()
        layout.mode = .custom
        layout.custom = UnitRect(x: 0, y: -0.1, width: 1, height: 1)
        layout.apps = ["example.good": right, " ": left, "example.bad": UnitRect(x: 0.9, y: 0, width: 0.4, height: 1)]
        layout.keepApps = ["example.chat", "\n", "?"]
        settings.soloLayouts = [display: layout, twin: SoloLayout(), transient: layout, "  ": layout]
        #expect(throws: SettingsError.self) { try SettingsValidation.validate(settings) }
        let decoded = try SettingsStore.decode(JSONEncoder().encode(settings))
        var expected = SoloLayout()
        expected.mode = .custom
        expected.apps = ["example.good": right]
        expected.keepApps = ["example.chat"]
        #expect(decoded.settings.soloLayouts == [display: expected, twin: SoloLayout()])
        #expect(!decoded.repairs.isEmpty)
        try SettingsValidation.validate(decoded.settings)
        #expect(SettingsValidation.repair(decoded.settings).repairs.isEmpty)
    }

    @Test func invalidIndividualFieldsFailStrictValidation() {
        var settings = TesseraSettings.defaults
        settings.soloLayouts = [display: SoloLayout()]
        settings.soloLayouts?[display]?.custom = UnitRect(x: 0, y: 0, width: 0, height: 1)
        #expect(throws: SettingsError.self) { try SettingsValidation.validate(settings) }
        settings.soloLayouts?[display]?.custom = nil
        settings.soloLayouts?[display]?.apps = ["example.app": UnitRect(x: 0, y: 0, width: 1, height: .infinity)]
        #expect(throws: SettingsError.self) { try SettingsValidation.validate(settings) }
        settings.soloLayouts?[display]?.apps = [:]
        settings.soloLayouts?[display]?.keepApps = [" "]
        #expect(throws: SettingsError.self) { try SettingsValidation.validate(settings) }
    }

    @Test func malformedEntriesPreserveOtherAppsAndDisplays() throws {
        let entry: [String: Any] = [
            "mode": "future-mode", "learn": "yes", "restoreOnOpen": true, "custom": ["width": 0.5],
            "apps": ["example.good": ["x": 0, "y": 0, "width": 0.5, "height": 1],
                     "example.bad": ["x": "invalid"], "example.missing": ["height": 1]],
            "keepApps": ["example.chat", 17, "example.browser"] as [Any],
        ]
        let input: [String: Any] = [display: entry, twin: ["mode": "half"], "other": "broken"]
        let result = try SettingsStore.decode(settingsData(input))
        var expected = SoloLayout()
        expected.restoreOnOpen = true
        expected.apps = ["example.good": left]
        expected.keepApps = ["example.chat", "example.browser"]
        var second = SoloLayout()
        second.mode = .half
        #expect(result.settings.soloLayouts == [display: expected, twin: second])
        #expect(result.settings.defaultGap == 15 && !result.repairs.isEmpty)
        let broken = try SettingsStore.decode(settingsData("unreadable"))
        #expect(broken.settings.soloLayouts == nil && broken.settings.defaultGap == 15)
        #expect(broken.repairs.count == 1)
    }

    @Test func excessSoloAppsAndKeepAppsAreRejectedOnSaveAndTrimmedOnRepair() throws {
        var layout = SoloLayout()
        for i in 0..<(SoloLayout.capacity + 10) {
            layout.apps[String(format: "example.app.%04d", i)] = left
        }
        for i in 0..<(SoloLayout.capacity + 5) {
            layout.keepApps.insert(String(format: "example.keep.%04d", i))
        }
        var settings = TesseraSettings.defaults
        settings.soloLayouts = [display: layout]

        #expect(throws: SettingsError.self) { try SettingsValidation.validate(settings) }
        let decoded = try SettingsStore.decode(JSONEncoder().encode(settings))
        let repaired = try #require(decoded.settings.soloLayouts?[display])
        #expect(repaired.apps.count == SoloLayout.capacity)
        #expect(repaired.keepApps.count == SoloLayout.capacity)
        #expect(decoded.repairs.count == 2)
        try SettingsValidation.validate(decoded.settings)
        #expect(SettingsValidation.repair(decoded.settings).repairs.isEmpty)
    }

    private func settingsData(_ layouts: Any) throws -> Data {
        let data = try JSONEncoder().encode(TesseraSettings.defaults)
        var root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        root["soloLayouts"] = layouts
        root["defaultGap"] = 15
        return try JSONSerialization.data(withJSONObject: root)
    }
}
