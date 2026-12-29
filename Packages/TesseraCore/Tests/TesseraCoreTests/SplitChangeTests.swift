import CoreGraphics
import Foundation
import TesseraIPC
import Testing
@testable import TesseraCore

@Suite struct SplitChangeTests {
    private func split(_ apps: [String], at seconds: TimeInterval) -> LearnedSplit { SplitMemoryTests.split(apps, at: seconds) }

    @Test func revertsAnUpdateToTheSplitBefore() {
        let before = split(["a", "b"], at: 1), after = split(["a", "b"], at: 2), other = split(["c"], at: 1)
        let change = SplitChange(key: after.key, before: before, after: after)
        #expect(change.reverted(in: [after, other]) == [other, before])
    }

    @Test func revertsAFirstSplitToNone() {
        let after = split(["a", "b"], at: 2)
        #expect(SplitChange(key: after.key, before: nil, after: after).reverted(in: [after]) == [])
    }

    @Test func leavesANewerEditAlone() {
        let before = split(["a", "b"], at: 1), after = split(["a", "b"], at: 2), newer = split(["a", "b"], at: 3)
        let change = SplitChange(key: after.key, before: before, after: after)
        #expect(change.reverted(in: [newer]) == nil)
        #expect(change.reverted(in: []) == nil)
    }

    @Test func usingTheSplitIsNotAnEdit() {
        let after = split(["a", "b"], at: 2), other = split(["c"], at: 1)
        let touched = SplitMemory.touch(after.key, in: [after, other])
        #expect(SplitChange(key: after.key, before: nil, after: after).reverted(in: touched) == [other])
    }

    @Test func bringsBackTheSplitThatMadeRoom() {
        let full = (0..<SplitMemory.capacity).map { split(["app\($0)"], at: TimeInterval($0)) }, new = split(["new"], at: 99)
        let (saved, change) = SplitChange.saving(new, into: full)
        #expect(saved.count == SplitMemory.capacity && change.evicted == [full[0]])
        let undone = change.reverted(in: saved)
        #expect(undone == full)
        // Saving it again (a Redo) makes the same room.
        #expect(undone.map { SplitChange.saving(new, into: $0).splits } == saved)
    }

    @Test func redoMakesTheEditAgainAndCanBeUndone() throws {
        let full = (0..<SplitMemory.capacity).map { split(["app\($0)"], at: TimeInterval($0)) }
        let before = split(["a", "b"], at: 1), after = split(["a", "b"], at: 2)
        let evicting = SplitChange.saving(split(["new"], at: 99), into: full)
        let edits: [([LearnedSplit], SplitChange)] = [
            ([after], SplitChange(key: after.key, before: before, after: after)),
            ([after], SplitChange(key: after.key, before: nil, after: after)),
            ([], SplitChange(key: before.key, before: before, after: nil)),
            (evicting.splits, evicting.change),
        ]
        for (made, change) in edits {
            let undone = try #require(change.reversed(in: made))
            let redone = try #require(undone.again.reversed(in: undone.splits))
            #expect(undone.splits != made && redone.splits == made)
            #expect(redone.again.reverted(in: made) == undone.splits)
            // Someone has saved another split since: that one stays.
            let newer = SplitMemory.upsert(split(change.key.apps, at: 200), into: undone.splits)
            #expect(undone.again.reversed(in: newer) == nil)
        }
    }

    @Test func evictedSplitDoesNotPushOutANewerOne() {
        let full = (0..<SplitMemory.capacity).map { split(["app\($0)"], at: TimeInterval($0)) }
        let (saved, change) = SplitChange.saving(split(["new"], at: 99), into: full)
        let later = SplitMemory.upsert(split(["later"], at: 100), into: saved)
        // One place is free again, and `app1` went to `later`: only the split this edit pushed out may take it.
        #expect(change.reverted(in: later)?.first == full[0])
        #expect(change.reverted(in: later)?.count == SplitMemory.capacity)
        let relearned = SplitMemory.upsert(split(["app0"], at: 101), into: saved)
        #expect(change.reverted(in: relearned)?.filter { $0.key == full[0].key }.map(\.updated) == [split(["app0"], at: 101).updated])
    }

    /// An older CLI and app exchange results without `errorCode` and `superseded`; each means something of its own.
    @Test func resultFieldsSurviveTheSocket() throws {
        func sent(_ result: CommandResult) throws -> CommandResult {
            try JSONDecoder().decode(CommandResult.self, from: JSONEncoder().encode(result))
        }
        let old = try JSONDecoder().decode(CommandResult.self, from: Data(#"{"ok":true,"message":"Tiled"}"#.utf8))
        #expect(old == CommandResult(ok: true, message: "Tiled"))
        let superseded = try sent(CommandResult(ok: false, message: "m", superseded: true))
        #expect(superseded.superseded == true && superseded.errorCode == nil)
        let timeout = try sent(.timeout("m"))
        #expect(timeout.errorCode == CommandResult.timeoutErrorCode && timeout.superseded == nil)
        let both = CommandResult(ok: false, message: "m", errorCode: "x", superseded: true)
        #expect(try sent(both) == both)
    }
}
