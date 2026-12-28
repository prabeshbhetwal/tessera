import Foundation
import Testing
@testable import TesseraCore

@Suite struct SettingsPersistenceRegressionTests {
    @Test func saveAndExportKeepUnknownFieldsOnSurvivingEntries() async throws {
        let (folder, file) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        var json = try object(JSONEncoder().encode(TesseraSettings.defaults))
        json["future"] = ["enabled": true]
        var ring = try #require(json["ring"] as? [String: Any])
        ring["futureMotion"] = "kept"
        json["ring"] = ring
        var keys = try #require(json["hotkeys"] as? [[String: Any]])
        keys[0]["futureKey"] = "deleted"
        keys[1]["futureKey"] = "kept"
        var chord = try #require(keys[1]["hotkey"] as? [String: Any])
        chord["futureChord"] = 12
        keys[1]["hotkey"] = chord
        json["hotkeys"] = keys
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        let store = SettingsStore(fileURL: file)
        var edited = await store.load().settings
        let deleted = edited.hotkeys.removeFirst().id
        let retained = edited.hotkeys.removeFirst().id
        edited.hotkeys.append(HotkeyBinding(id: retained, hotkey: .init(keyCode: 15, modifiers: [.option]), command: .undo))
        edited.defaultGap = 20
        let exported = folder.appendingPathComponent("exported.json")
        try await store.export(edited, to: exported)
        try await store.save(edited)
        for url in [exported, file] {
            let bytes = try Data(contentsOf: url)
            let output = try object(bytes)
            #expect(try JSONDecoder().decode(TesseraSettings.self, from: bytes) == edited)
            #expect(output["future"] as? [String: Bool] == ["enabled": true])
            #expect((output["ring"] as? [String: Any])?["futureMotion"] as? String == "kept")
            let bindings = try #require(output["hotkeys"] as? [[String: Any]])
            #expect(!bindings.contains { $0["id"] as? String == deleted || $0["futureKey"] as? String == "deleted" })
            let last = try #require(bindings.last)
            #expect(last["futureKey"] as? String == "kept")
            #expect((last["hotkey"] as? [String: Any])?["futureChord"] as? Int == 12)
        }
    }

    @Test func replacementBacksUpExactBytesAndPendingEdits() async throws {
        let (folder, file) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        var json = try object(JSONEncoder().encode(TesseraSettings.defaults))
        json["future"] = "keep"
        let original = try JSONSerialization.data(withJSONObject: json) + Data("\n\n".utf8)
        try original.write(to: file)
        let store = SettingsStore(fileURL: file)
        var pending = await store.load().settings
        pending.hudSeconds = 5
        try await store.replace(with: .defaults, previous: pending)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let backup = try #require(files.first { $0.lastPathComponent.hasPrefix("settings.before-import-") })
        #expect(try Data(contentsOf: backup) == original)
        #expect(try files.filter { $0 != file && $0 != backup }.contains {
            try SettingsStore.decode(Data(contentsOf: $0)).settings == pending
        })
    }

    @Test func changedDiskFileKeepsBothVersions() async throws {
        let (folder, file) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SettingsStore(fileURL: file)
        _ = await store.load()
        try await store.save(.defaults)
        var edited = TesseraSettings.defaults
        edited.hudSeconds = 5
        let sameBytes = try Data(contentsOf: file)
        try sameBytes.write(to: file, options: .atomic)
        try await store.save(edited)
        var disk = edited
        disk.defaultGap = 30
        let external = try JSONEncoder().encode(disk)
        try external.write(to: file, options: .atomic)
        edited.defaultPadding = 12
        await #expect(throws: (any Error).self) { try await store.save(edited) }
        #expect(try Data(contentsOf: file) == external)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(try files.filter { $0 != file }.contains {
            try SettingsStore.decode(Data(contentsOf: $0)).settings == edited
        })
    }

    @Test func pointingCanBeReenabledWithoutResizingTheRing() throws {
        var settings = TesseraSettings.defaults
        settings.ring.pointing = false
        settings.ring.radius = 100
        settings.ring.thickness = 22
        settings.ring.flickDistance = 90
        try SettingsValidation.validate(settings)
        settings.ring.setPointing(true)
        try SettingsValidation.validate(settings)
        #expect(settings.ring.radius == 100 && settings.ring.thickness == 22)
        #expect(settings.ring.flickDistance == 111)
    }

    @Test func unreachableTriggerAndDuplicateCyclesAreRepaired() throws {
        var settings = TesseraSettings.defaults
        settings.trigger.keyCodes = [59, 0]
        settings.cycles = [
            Cycle(name: "left", steps: [.action(.leftHalf)]),
            Cycle(name: "left", steps: [.action(.topHalf)]),
            Cycle(name: "left 2", steps: [.action(.rightHalf)]),
        ]
        let decoded = try SettingsStore.decode(JSONEncoder().encode(settings))
        var machine = TriggerMachine(chord: decoded.settings.trigger)
        #expect(machine.handleModifierMask(TriggerMachine.modifierBit(59), location: .zero).outputs == [.open(origin: .zero)])
        #expect(decoded.settings.cycles.map(\.name) == ["left", "left 3", "left 2"])
        #expect(decoded.settings.cycles.map(\.steps) == settings.cycles.map(\.steps))
        #expect(decoded.repairs.count == 2)
    }

    @Test func manyMalformedExclusionsKeepTheValidEntries() throws {
        var json = try object(JSONEncoder().encode(TesseraSettings.defaults))
        json["excludedBundleIDs"] = ["com.example.first"] + (0..<2_000).map { _ in NSNull() as Any } + ["com.example.last"]
        let decoded = try SettingsStore.decode(JSONSerialization.data(withJSONObject: json))
        #expect(decoded.settings.excludedBundleIDs == ["com.example.first", "com.example.last"])
        #expect(!decoded.repairs.isEmpty)
    }

    private func fixture() throws -> (URL, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (folder, folder.appendingPathComponent("settings.json"))
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
