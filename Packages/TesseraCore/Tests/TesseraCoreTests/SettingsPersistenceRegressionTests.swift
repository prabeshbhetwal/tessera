import Foundation
import Testing
@testable import TesseraCore

@Suite struct SettingsPersistenceRegressionTests {
    @Test func rollingBackupsLeaveUnrelatedFilesAndDirectoriesAlone() async throws {
        let (folder, file) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let prefix = "settings.before-import-"
        let directory = folder.appendingPathComponent(prefix + UUID().uuidString + ".json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let other = folder.appendingPathComponent(prefix + "manual.json")
        let bytes = Data("unrelated".utf8)
        try bytes.write(to: other)
        for _ in 0..<11 {
            try bytes.write(to: folder.appendingPathComponent(prefix + UUID().uuidString + ".json"))
        }
        try JSONEncoder().encode(TesseraSettings.defaults).write(to: file)
        let store = SettingsStore(fileURL: file)
        let current = await store.load().settings
        try await store.replace(with: .defaults, previous: current)
        #expect(try Data(contentsOf: other) == bytes)
        #expect(try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(prefix) }.count == 12)
    }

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
        let first = try await conflict(store, edited)
        edited.hudSeconds = 6
        let second = try await conflict(store, edited)
        #expect(first == second)
        #expect(try SettingsStore.decode(Data(contentsOf: second)).settings == edited)
        #expect(try Data(contentsOf: file) == external)

        let reopened = SettingsStore(fileURL: file)
        _ = await reopened.load()
        try sameBytes.write(to: file, options: .atomic)
        let third = try await conflict(reopened, edited)
        #expect(third != second)
        #expect(try SettingsStore.decode(Data(contentsOf: second)).settings == edited)
    }

    @Test func unreadableReplacementReportsTheReadError() async throws {
        let (folder, file) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SettingsStore(fileURL: file)
        try await store.save(.defaults)
        let original = folder.appendingPathComponent("original")
        try FileManager.default.moveItem(at: file, to: original)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        var edited = TesseraSettings.defaults
        edited.hudSeconds = 5
        let message: String
        do {
            try await store.save(edited)
            Issue.record("Expected an unreadable settings file")
            return
        } catch SettingsError.invalid(let problem) {
            message = problem
        }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let copy = try #require(files.first { $0.lastPathComponent.hasPrefix("settings.unsaved-") })
        #expect(try SettingsStore.decode(Data(contentsOf: copy)).settings == edited)
        #expect(message == "Choose a regular settings file. Saved a recovery copy as “\(copy.lastPathComponent)” in Tessera’s settings folder.")
    }

    @Test func repairOnlyLoadUsesTheNormalJSONFormat() async throws {
        let (folder, file) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        var json = try object(JSONEncoder().encode(TesseraSettings.defaults))
        json["excludedBundleIDs"] = [NSNull(), "com.example.keep"]
        let original = try JSONSerialization.data(withJSONObject: json)
        try original.write(to: file)
        let loaded = await SettingsStore(fileURL: file).load()
        let backup = try #require(loaded.repairBackup)
        #expect(try Data(contentsOf: backup) == original)
        json["excludedBundleIDs"] = ["com.example.keep"]
        let formatted = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        #expect(try Data(contentsOf: file) == formatted)
    }

    @Test func unknownFieldsFollowReorderedCyclesAndThemesAndDisappearWithDeletion() async throws {
        let (folder, file) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        var settings = TesseraSettings.defaults
        settings.cycles.append(Cycle(name: "third", steps: [.action(.maximize)]))
        settings.customThemes = ["first", "second", "third"].map { name in
            var theme = Theme.default
            theme.name = name
            return theme
        }
        var json = try object(JSONEncoder().encode(settings))
        for key in ["cycles", "customThemes"] {
            var entries = try #require(json[key] as? [[String: Any]])
            for index in entries.indices { entries[index]["future"] = entries[index]["name"] }
            json[key] = entries
        }
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        let store = SettingsStore(fileURL: file)
        var edited = await store.load().settings
        edited.cycles = [edited.cycles[2], edited.cycles[0]]
        edited.customThemes = [edited.customThemes[2], edited.customThemes[0]]
        try await store.save(edited)
        let output = try object(Data(contentsOf: file))
        for (key, names) in [("cycles", ["third", "left"]), ("customThemes", ["third", "first"])] {
            let entries = try #require(output[key] as? [[String: Any]])
            #expect(entries.compactMap { $0["name"] as? String } == names)
            #expect(entries.compactMap { $0["future"] as? String } == names)
        }
    }

    /// Each cycle is a name and a step; `kept` is whose unknown field each edited cycle should have.
    struct CycleEdit: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var before = [("a", WindowAction.leftHalf), ("b", .rightHalf), ("c", .maximize)]
        var after: [(String, WindowAction)]
        var kept: [String?]
    }

    @Test(arguments: [
        CycleEdit(testDescription: "rename", after: [("a", .leftHalf), ("new", .rightHalf), ("c", .maximize)], kept: ["a", "b", "c"]),
        CycleEdit(testDescription: "rename and reorder", after: [("c", .maximize), ("new", .leftHalf), ("b", .rightHalf)], kept: ["c", "a", "b"]),
        CycleEdit(testDescription: "delete and add", after: [("a", .leftHalf), ("c", .maximize), ("new", .topHalf)], kept: ["a", "c", nil]),
        CycleEdit(testDescription: "two renames", after: [("x", .leftHalf), ("y", .rightHalf), ("c", .maximize)], kept: ["a", "b", "c"]),
        CycleEdit(testDescription: "two renames that pass a name on", after: [("x", .leftHalf), ("a", .rightHalf), ("c", .maximize)],
                  kept: [nil, "a", "c"]),
        CycleEdit(testDescription: "reset to the defaults", before: [("left", .rightHalf), ("right", .topHalf), ("extra", .leftHalf)],
                  after: [("left", .leftHalf), ("right", .rightHalf)], kept: ["left", "right"]),
        CycleEdit(testDescription: "two renames of cycles with the same steps", before: [("a", .maximize), ("b", .maximize)],
                  after: [("x", .maximize), ("y", .maximize)], kept: [nil, nil]),
        CycleEdit(testDescription: "delete, then edit another to match", after: [("b", .leftHalf), ("c", .maximize)], kept: ["b", "c"]),
    ])
    func unknownFieldsFollowARenamedCycleOnlyWhenItIsClear(_ edit: CycleEdit) async throws {
        let (folder, file) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        var settings = TesseraSettings.defaults
        settings.cycles = edit.before.map { Cycle(name: $0.0, steps: [.action($0.1)]) }
        var json = try object(JSONEncoder().encode(settings))
        var entries = try #require(json["cycles"] as? [[String: Any]])
        for index in entries.indices { entries[index]["future"] = entries[index]["name"] }
        json["cycles"] = entries
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        let store = SettingsStore(fileURL: file)
        var edited = await store.load().settings
        edited.cycles = edit.after.map { Cycle(name: $0.0, steps: [.action($0.1)]) }
        try await store.save(edited)
        let output = try #require(object(Data(contentsOf: file))["cycles"] as? [[String: Any]])
        #expect(output.map { $0["name"] as? String } == edit.after.map(\.0))
        #expect(output.map { $0["future"] as? String } == edit.kept)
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

    @Test(arguments: ["excludedBundleIDs", "autoTileExcludedBundleIDs"])
    func manyMalformedExclusionsKeepTheValidEntries(_ key: String) throws {
        var json = try object(JSONEncoder().encode(TesseraSettings.defaults))
        let names = ["com.example.first", "com.example.last"]
        json[key] = [names[0]] + (0..<2_001).map { _ in NSNull() as Any } + [names[1]]
        let decoded = try SettingsStore.decode(JSONSerialization.data(withJSONObject: json))
        let actual = key == "excludedBundleIDs" ? decoded.settings.excludedBundleIDs : decoded.settings.autoTileExcludedBundleIDs
        #expect(actual == names)
        #expect(decoded.repairs.count == 1)
    }

    private func conflict(_ store: SettingsStore, _ settings: TesseraSettings) async throws -> URL {
        do {
            try await store.save(settings)
            Issue.record("Expected an external settings change")
            throw CocoaError(.fileWriteUnknown)
        } catch let conflict as SettingsStore.ExternalChange {
            let recovery = try #require(conflict.recovery)
            #expect(recovery.lastPathComponent.hasPrefix("settings.unsaved-"))
            return recovery
        }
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
