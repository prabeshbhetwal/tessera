import Foundation
import Testing
@testable import TesseraCore

/// Splits the user saved with Remember Split, and what the new stored fields mean to settings files.
@Suite struct SplitPinTests {
    private func split(_ app: String, pinned: Bool? = nil) -> LearnedSplit {
        var split = SplitMemoryTests.split([app])
        split.pinned = pinned
        return split
    }

    private func full(pinned: (Int) -> Bool) -> [LearnedSplit] {
        (0..<SplitMemory.capacity).map { split("app\($0)", pinned: pinned($0) ? true : nil) }
    }

    @Test func theOldestUnpinnedSplitMakesRoom() {
        let saved = SplitMemory.upsert(split("new"), into: full { $0 < 3 })
        #expect(saved.count == SplitMemory.capacity)
        #expect(saved.prefix(4).map(\.key.apps) == [["app0"], ["app1"], ["app2"], ["app4"]])
        #expect(saved.last?.key.apps == ["new"])
    }

    @Test func learningOverAPinnedSplitKeepsThePin() {
        let (saved, change) = SplitChange.saving(split("a"), into: [split("a", pinned: true), split("b")])
        #expect(saved.map(\.pinned) == [nil, true])
        #expect(change.reverted(in: saved) == [split("b"), split("a", pinned: true)])
    }

    @Test func nothingPinnedIsDroppedWhenEveryPlaceIsTaken() {
        let all = full { _ in true }
        #expect(SplitMemory.upsert(split("new"), into: all) == all)
        #expect(SplitMemory.upsert(split("new", pinned: true), into: all) == all)
        #expect(SplitMemory.upsert(split("app4"), into: all).last == split("app4", pinned: true))
        let (saved, change) = SplitChange.saving(split("new"), into: all)
        #expect(saved == all && change.after == nil && change.reverted(in: saved) == all)
    }

    @Test func repairKeepsPinnedSplits() {
        var settings = TesseraSettings.defaults
        settings.learnedSplits = [split("mine", pinned: true)] + full { _ in false }
        let fixed = SettingsValidation.repair(settings)
        #expect(!fixed.repairs.isEmpty)
        #expect(fixed.settings.learnedSplits.count == SplitMemory.capacity)
        #expect(fixed.settings.learnedSplits.first == split("mine", pinned: true))
    }

    /// A split from before the fields existed loads as it was and is written back without them.
    @Test func olderSplitsAreUnchanged() throws {
        let json = #"{"key":{"display":"d","apps":["a"]},"slots":[{"bundleID":"a","rect":{"x":0,"y":0,"width":1,"height":1}}],"updated":5}"#
        let old = try JSONDecoder().decode(LearnedSplit.self, from: Data(json.utf8))
        #expect(old.gap == nil && old.usableWidth == nil && old.usableHeight == nil && old.pinned == nil && old.slots.count == 1)
        let written = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        #expect(Set(written.keys) == ["key", "slots", "updated"])
    }

    /// Unreadable new fields cost only themselves, never the split.
    @Test func unreadableFieldsAreResetAndTheSplitKept() throws {
        var settings = TesseraSettings.defaults
        settings.learnedSplits = [split("a")]
        var root = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        var entry = try #require((root["learnedSplits"] as? [[String: Any]])?.first)
        entry["gap"] = "wide"
        entry["usableWidth"] = "wide"
        entry["usableHeight"] = [1]
        entry["pinned"] = 7
        root["learnedSplits"] = [entry]
        let (loaded, repairs, _) = try LenientSettingsDecoder.decode(JSONSerialization.data(withJSONObject: root))
        #expect(loaded.learnedSplits == [split("a")])
        #expect(repairs.count == 4)
    }
}
