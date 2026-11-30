import Foundation
import Testing
@testable import TesseraCore

@Suite struct SettingsReplacementTests {
    @Test func explicitReplacementBacksUpTheExistingSettings() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("settings.json")
        let store = SettingsStore(fileURL: file)
        var previous = TesseraSettings.defaults
        previous.hudSeconds = 3
        try await store.save(previous)
        let original = try Data(contentsOf: file)

        var imported = previous
        imported.hudSeconds = 5
        try await store.replace(with: imported)

        let backups = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("settings.before-import-") }
        #expect(backups.count == 1)
        let backup = try #require(backups.first)
        #expect(try Data(contentsOf: backup) == original)
        #expect(await store.load().settings.hudSeconds == 5)
    }

    @Test func firstImportCanBackUpInMemorySettings() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let folder = directory.appendingPathComponent("Tessera")
        let store = SettingsStore(fileURL: folder.appendingPathComponent("settings.json"))
        var imported = TesseraSettings.defaults
        imported.hudSeconds = 5
        try await store.replace(with: imported, previous: .defaults)

        #expect(await store.load().settings.hudSeconds == 5)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let backup = try #require(files.first { $0.lastPathComponent.hasPrefix("settings.before-import-") })
        #expect(try SettingsStore.decode(Data(contentsOf: backup)).settings == .defaults)
    }

    @Test func aProtectedFileSurvivesImportAndAnAttemptedExportAlias() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("settings.json")
        let alias = folder.appendingPathComponent("alias.json")
        let store = SettingsStore(fileURL: file)
        let bytes = Data(#"{"schemaVersion":999}"#.utf8)
        try bytes.write(to: file)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)

        #expect(await store.load().saveRefusal == .newerSchema(999))
        await #expect(throws: SettingsStore.SaveRefusal.self) { try await store.replace(with: .defaults) }
        await #expect(throws: SettingsError.self) { try await store.export(.defaults, to: alias) }
        #expect(try Data(contentsOf: file) == bytes)
    }
}
