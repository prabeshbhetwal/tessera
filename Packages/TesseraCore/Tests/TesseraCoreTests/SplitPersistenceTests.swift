import Foundation
import Testing
@testable import TesseraCore

/// What a remembered split keeps when Tessera saves its settings, quits and opens again.
@Suite struct SplitPersistenceTests {
    private func split(_ app: String, gap: Double? = nil, pinned: Bool? = nil) -> LearnedSplit {
        var split = SplitMemoryTests.split([app])
        (split.gap, split.pinned) = (gap, pinned)
        if gap != nil { (split.usableWidth, split.usableHeight) = (2000, 1125) }
        return split
    }

    /// Writes `splits`, each with a field this version doesn't know that names its app.
    private func file(holding splits: [LearnedSplit]) throws -> URL {
        var settings = TesseraSettings.defaults
        settings.learnedSplits = splits
        var root = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        root["learnedSplits"] = try #require(root["learnedSplits"] as? [[String: Any]]).enumerated().map { index, entry in
            entry.merging(["future": splits[index].key.apps[0]]) { $1 }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("settings.json")
        try JSONSerialization.data(withJSONObject: root).write(to: file)
        return file
    }

    private func futures(in file: URL) throws -> [String?] {
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        return try #require(root?["learnedSplits"] as? [[String: Any]]).map { $0["future"] as? String }
    }

    @Test func gapSizePinAndOrderOfUseSurviveReopening() async throws {
        let file = try file(holding: [split("a"), split("b", gap: 10, pinned: true), split("c", gap: 10)])
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = SettingsStore(fileURL: file)
        var settings = await store.load().settings
        // "a" is used, "b" is learned again at a new gap, then "c" is used.
        var splits = SplitMemory.touch(split("a").key, in: settings.learnedSplits)
        splits = SplitMemory.upsert(split("b", gap: 24), into: splits)
        settings.learnedSplits = SplitMemory.touch(split("c").key, in: splits)
        try await store.save(settings)

        let reopened = await SettingsStore(fileURL: file).load().settings.learnedSplits
        #expect(reopened == [split("a"), split("b", gap: 24, pinned: true), split("c", gap: 10)])
        settings.learnedSplits = SplitMemory.touch(split("a").key, in: reopened)
        try await store.save(settings)
        #expect(await SettingsStore(fileURL: file).load().settings.learnedSplits
            == [split("b", gap: 24, pinned: true), split("c", gap: 10), split("a")])
        #expect(try futures(in: file) == ["b", "c", "a"], "each split keeps its own unknown field")
    }

    /// Loading a file with too many splits drops the oldest unpinned one, and nobody else's fields move.
    @Test func aPinnedSplitKeepsItsOwnFieldsWhenOlderOnesAreDropped() async throws {
        let all = [split("mine", gap: 10, pinned: true)] + (0..<SplitMemory.capacity).map { split("app\($0)") }
        let file = try file(holding: all)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = SettingsStore(fileURL: file)
        var settings = await store.load().settings
        #expect(settings.learnedSplits == [all[0]] + all.dropFirst(2))
        settings.hudSeconds = 5
        try await store.save(settings)
        #expect(await SettingsStore(fileURL: file).load().settings.learnedSplits == settings.learnedSplits)
        #expect(try futures(in: file) == settings.learnedSplits.map { $0.key.apps[0] })
    }
}
