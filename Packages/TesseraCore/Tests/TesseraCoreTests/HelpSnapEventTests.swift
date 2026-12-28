import CoreGraphics
import Foundation
import Testing
@testable import TesseraCore

/// Snaps, cycles and Undo are explained on request, dated, and never announced as tips (PRO-178).
@Suite struct HelpSnapEventTests {
    private static let usable = CGRect(x: 0, y: 0, width: 3840, height: 1000)
    private static let left = CGRect(x: 0, y: 0, width: 1915, height: 1000)

    private func event(_ kind: HelpEventKind, source: CommandSource = .ring) -> HelpEvent {
        HelpEvent(kind: kind, source: source, displayKey: "d", displayName: "CHG90", apps: ["Safari"], frames: [Self.left],
                  usable: Self.usable, portrait: false, key: nil, split: nil, previousSplit: nil)
    }

    private func body(_ kind: HelpEventKind) -> String { CoachScript.steps(for: event(kind))[0].body }

    @Test func aSnapReplacesAnOlderEventAsTheLatest() {
        var journal = HelpJournal()
        journal.record(event(.splitLearned))
        journal.record(event(.snapped(app: "Safari", frame: Self.left, neighbours: [])))
        #expect(journal.latest?.kind == .snapped(app: "Safari", frame: Self.left, neighbours: []))
        journal.record(event(.undone(windows: 1)))
        #expect(journal.latest?.kind == .undone(windows: 1))
    }

    @Test func aBurstOfSnapsKeepsTheLastTile() {
        let key = SplitKey(display: "d", bundleIDs: ["a", "b"])
        var tile = event(.tiled(usedSplit: true)), next = event(.tiled(usedSplit: false))
        (tile.key, next.key) = (key, key)
        var journal = HelpJournal()
        journal.record(tile)
        for _ in 0..<12 { journal.record(event(.snapped(app: "Safari", frame: Self.left, neighbours: []))) }
        journal.record(next)
        #expect(journal.lastTile(for: key, before: next.id)?.id == tile.id)
    }

    @Test(arguments: [CommandSource.ring, .hotkey, .menu])
    func everydayMovesNeverShowATip(source: CommandSource) {
        var policy = CoachPolicy()
        let context = CoachContext(ringOpen: false, mouseDown: false, secondsSinceTyping: 10, coachShowing: false, now: Date())
        for kind in [HelpEventKind.snapped(app: "Safari", frame: Self.left, neighbours: ["Notes"]), .undone(windows: 2)] {
            #expect(policy.presentation(for: event(kind, source: source), help: HelpSettings(), previousTile: nil,
                                        context: context) == nil)
        }
    }

    @Test func copySaysWhereTheWindowWentAndWhatFollowed() {
        #expect(body(.snapped(app: "Safari", frame: Self.left, neighbours: []))
            == "Safari now takes up half of CHG90’s width.")
        #expect(body(.snapped(app: "Safari", frame: Self.usable, neighbours: [])) == "Safari now takes up all of CHG90.")
        let quarter = CGRect(x: 0, y: 500, width: 1915, height: 495)
        #expect(body(.snapped(app: "Safari", frame: quarter, neighbours: ["Notes", "Dia"]))
            == "Safari now takes up half of the width and half of the height of CHG90, and Tessera fitted Notes and Dia around it. You can turn this off in Settings › Splits.")
        #expect(body(.snapped(app: "Safari", frame: Self.left, neighbours: [], filled: ["Mail", "Dia"]))
            == "Safari now takes up half of CHG90’s width. Mail and Dia filled the space it left. You can turn this off in Settings › Splits.")
        #expect(body(.snapped(app: "Safari", frame: Self.left, neighbours: ["Notes"], filled: ["Mail"],
                              cycle: .init(name: "Halves", step: 2, count: 3)))
            == "Step 2 of 3 in your “Halves” cycle: Safari now takes up half of CHG90’s width, and Tessera fitted Notes around it. Mail filled the space it left. You can turn this off in Settings › Splits.")
        #expect(body(.undone(windows: 1)) == "Tessera put the window back where it was.")
        #expect(body(.undone(windows: 3)) == "Tessera put 3 windows back where they were.")
    }

    @Test(arguments: [(-5.0, "Just now"), (0, "Just now"), (59, "Just now"), (60, "1 minute ago"), (3599, "59 minutes ago"),
                      (3600, "1 hour ago"), (86_399, "23 hours ago"), (172_800, "2 days ago")])
    func age(seconds: Double, expected: String) {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(CoachCopy.age(of: now.addingTimeInterval(-seconds), now: now) == expected)
    }

    @Test func aTipIsSeenOnlyOnceItsCardCloses() {
        var receipt = TipReceipt()
        #expect(receipt.closed().isEmpty)
        receipt.shown([.tiledEqual])
        receipt.shown([.splitLearned])
        #expect(receipt.closed() == ["tiledEqual", "splitLearned"])
        #expect(receipt.closed().isEmpty)
        receipt.shown([.gapFilled])
        receipt.interrupted()
        #expect(receipt.closed().isEmpty)
    }
}
