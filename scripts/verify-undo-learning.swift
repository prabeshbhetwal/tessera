import AppKit
import TesseraCore

/// What a balanced snap learns, and what Undo does with it (PRO-175 items 1 to 4).
enum VerifyUndoLearning {
    private typealias Fixture = ExecutorFixture

    @MainActor static func run() async throws {
        let checks = CheckList()
        await twoLearningSnaps(checks)
        await learningSnapThenPlainMove(checks)
        await newerEditSurvives(checks)
        await watchesUnderItsOwnTicket(checks)
        await tileEvenlyNeverLearns(checks)
        await keepsResizePreferences(checks)
        try checks.finish()
    }

    /// Two apps side by side, already watched, and a third window off the display's visible list.
    @MainActor private static func pair() -> Fixture {
        let fixture = Fixture(ClosePriorityFixture([
            ("fixture.a", Fixture.rect(0, 1920)), ("fixture.b", Fixture.rect(1920, 1920)),
            ("fixture.hidden", Fixture.rect(100, 700)),
        ], frontToBack: [0, 1]))
        fixture.watchers.watch(fixture.windows.visible(), display: fixture.display)
        return fixture
    }

    @MainActor private static func twoLearningSnaps(_ checks: CheckList) async {
        let fixture = pair()
        defer { fixture.watchers.stop() }
        _ = await fixture.snap(0, to: Fixture.rect(0, 1280))
        let first = fixture.saved([0, 1])
        _ = await fixture.snap(0, to: Fixture.rect(0, 2560))
        let second = fixture.saved([0, 1])
        checks.expect(first != nil && second != nil && first != second, "Each balanced snap learns its own split")
        try? await fixture.executor.undoLast()
        checks.expect(fixture.saved([0, 1]) == first && fixture.frame(0).width == 1280,
                      "Undo puts back the split and frames of the snap before")
        try? await fixture.executor.undoLast()
        checks.expect(fixture.saved([0, 1]) == nil && fixture.frame(0).width == 1920,
                      "A second Undo removes the first learned split too")
    }

    @MainActor private static func learningSnapThenPlainMove(_ checks: CheckList) async {
        let fixture = pair()
        defer { fixture.watchers.stop() }
        _ = await fixture.snap(0, to: Fixture.rect(0, 1280))
        let learned = fixture.saved([0, 1])
        _ = await fixture.executor.place(fixture.windows.windows[2], current: fixture.frame(2),
                                         goal: Fixture.rect(300, 700), manual: false)
        try? await fixture.executor.undoLast()
        checks.expect(learned != nil && fixture.saved([0, 1]) == learned && fixture.frame(2).minX == 100,
                      "Undoing a later plain move keeps an earlier snap's split")
        try? await fixture.executor.undoLast()
        checks.expect(fixture.saved([0, 1]) == nil && fixture.frame(0).width == 1920,
                      "Undoing the snap after that plain move removes its split")
    }

    @MainActor private static func newerEditSurvives(_ checks: CheckList) async {
        let fixture = pair()
        defer { fixture.watchers.stop() }
        _ = await fixture.snap(0, to: Fixture.rect(0, 1280))
        let edited = VerifyClosePriority.split(["fixture.a", "fixture.b"], widths: [1000, 2840], updated: 9, display: fixture.key)
        fixture.model.settings.learnedSplits = SplitMemory.upsert(edited, into: fixture.model.settings.learnedSplits)
        try? await fixture.executor.undoLast()
        checks.expect(fixture.saved([0, 1]) == edited && fixture.frame(0).width == 1920,
                      "Undo leaves a split edited since the snap alone")
    }

    @MainActor private static func watchesUnderItsOwnTicket(_ checks: CheckList) async {
        let fixture = Fixture(ClosePriorityFixture([
            ("fixture.a", Fixture.rect(0, 1920)), ("fixture.b", Fixture.rect(1920, 1920)),
        ], frontToBack: [0, 1]))
        defer { fixture.watchers.stop() }
        fixture.model.settings.splitLearnsFromSnaps = false
        _ = await fixture.snap(0, to: Fixture.rect(0, 1280))
        checks.expect(fixture.watchers.watchers[fixture.key]?.watches(fixture.windows.visible()) == true,
                      "A balanced snap's group is watched as soon as it lands")
    }

    @MainActor private static func tileEvenlyNeverLearns(_ checks: CheckList) async {
        let fixture = pair()
        defer { fixture.watchers.stop() }
        let kept = VerifyClosePriority.split(["fixture.a", "fixture.b"], widths: [1000, 2840], updated: 1, display: fixture.key)
        fixture.model.settings.learnedSplits = [kept]
        _ = await fixture.snap(0, to: Fixture.rect(0, 1280))
        fixture.model.settings.learnedSplits = [kept]
        _ = try? await fixture.executor.tile(.index(1), evenly: true, source: .automation)
        _ = await fixture.snap(0, to: Fixture.rect(0, 2560))
        let key = SplitKey(display: fixture.key, bundleIDs: ["fixture.a", "fixture.b"])
        checks.expect(fixture.saved([0, 1]) == kept && fixture.frame(1).width == 1280,
                      "A snap after Tile Evenly moves the neighbour and keeps the learned split")
        checks.expect(fixture.watchers.noLearn.contains(key) && fixture.watchers.watchers[fixture.key]?.learns == false,
                      "A snap after Tile Evenly leaves the group's watch not learning")
    }

    @MainActor private static func keepsResizePreferences(_ checks: CheckList) async {
        let fixture = pair()
        defer { fixture.watchers.stop() }
        var previous = VerifyClosePriority.split(["fixture.a", "fixture.b"], widths: [1000, 2840], updated: 1, display: fixture.key)
        previous.recordResize(previous.slots[0], usable: fixture.windows.usable)
        fixture.model.settings.learnedSplits = [previous]
        _ = await fixture.snap(0, to: Fixture.rect(0, 1280))
        let learned = fixture.saved([0, 1])
        checks.expect(learned?.slots != previous.slots && previous.resizePreferences?.isEmpty == false
                          && learned?.resizePreferences == previous.resizePreferences,
                      "A learning snap carries the split's resize preferences over")
    }
}
