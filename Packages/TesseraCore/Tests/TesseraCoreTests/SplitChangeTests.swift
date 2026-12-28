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

    /// An older CLI and app exchange results without the field.
    @Test func resultWithoutSupersededStillDecodes() throws {
        let old = try JSONDecoder().decode(CommandResult.self, from: Data(#"{"ok":true,"message":"Tiled"}"#.utf8))
        #expect(old == CommandResult(ok: true, message: "Tiled"))
        let superseded = CommandResult(ok: false, message: "m", superseded: true)
        #expect(try JSONDecoder().decode(CommandResult.self, from: JSONEncoder().encode(superseded)) == superseded)
    }
}
