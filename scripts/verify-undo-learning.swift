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
        await undoneTileEvenlyLearnsAgain(checks)
        await learningChosenSinceSurvivesUndo(checks)
        await learningFollowsEachUndo(checks)
        await choiceMadeBetweenUndosStays(checks)
        await repeatedTileEvenlyIsNoNewerChoice(checks)
        await rememberSplitLearnsAgain(checks)
        await stoppedTileTakesBackOnlyItsOwnChoice(checks)
        await keepsResizePreferences(checks)
        await evictedSplitComesBack(checks)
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
        _ = await fixture.undo()
        checks.expect(fixture.saved([0, 1]) == first && fixture.frame(0) == Fixture.rect(0, 1280)
                          && fixture.frame(1) == Fixture.rect(1280, 2560),
                      "One Undo puts back the split and both windows of the snap before")
        _ = await fixture.undo()
        checks.expect(fixture.saved([0, 1]) == nil && fixture.frame(0) == Fixture.rect(0, 1920)
                          && fixture.frame(1) == Fixture.rect(1920, 1920),
                      "A second Undo removes the first learned split and puts both windows back")
    }

    @MainActor private static func learningSnapThenPlainMove(_ checks: CheckList) async {
        let fixture = pair()
        defer { fixture.watchers.stop() }
        _ = await fixture.snap(0, to: Fixture.rect(0, 1280))
        let learned = fixture.saved([0, 1])
        _ = await fixture.executor.place(fixture.windows.windows[2], current: fixture.frame(2),
                                         goal: Fixture.rect(300, 700), manual: false)
        _ = await fixture.undo()
        checks.expect(learned != nil && fixture.saved([0, 1]) == learned && fixture.frame(2).minX == 100,
                      "Undoing a later plain move keeps an earlier snap's split")
        _ = await fixture.undo()
        checks.expect(fixture.saved([0, 1]) == nil && fixture.frame(0).width == 1920,
                      "Undoing the snap after that plain move removes its split")
    }

    @MainActor private static func newerEditSurvives(_ checks: CheckList) async {
        let fixture = pair()
        defer { fixture.watchers.stop() }
        _ = await fixture.snap(0, to: Fixture.rect(0, 1280))
        let edited = VerifyClosePriority.split(["fixture.a", "fixture.b"], widths: [1000, 2840], updated: 9, display: fixture.key)
        fixture.model.settings.learnedSplits = SplitMemory.upsert(edited, into: fixture.model.settings.learnedSplits)
        _ = await fixture.undo()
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

    @MainActor private static func undoneTileEvenlyLearnsAgain(_ checks: CheckList) async {
        let fixture = pair()
        defer { fixture.watchers.stop() }
        _ = await fixture.snap(0, to: Fixture.rect(0, 1280))
        let tiled = (try? await fixture.executor.tile(.index(1), evenly: true, source: .automation))?.ok == true
        let evenly = fixture.watchers.watchers[fixture.key]?.learns == false
        _ = await fixture.undo()
        checks.expect(tiled && evenly && fixture.frame(0).width == 1280 && fixture.watchers.noLearn.isEmpty
                          && fixture.watchers.watchers[fixture.key]?.learns == true,
                      "Undoing Tile Evenly lets the group learn again")
    }

    @MainActor private static func learningChosenSinceSurvivesUndo(_ checks: CheckList) async {
        let fixture = pair()
        defer { fixture.watchers.stop() }
        fixture.model.settings.learnedSplits = [
            VerifyClosePriority.split(["fixture.a", "fixture.b"], widths: [1000, 2840], updated: 1, display: fixture.key),
        ]
        _ = await fixture.snap(0, to: Fixture.rect(0, 1280))
        _ = try? await fixture.executor.tile(.index(1), evenly: true, source: .automation)
        _ = try? await fixture.executor.tile(.index(1), evenly: false, source: .automation)
        // What Remember Split does for a group, without its Accessibility check.
        fixture.watchers.watch(fixture.windows.visible(), display: fixture.display, learns: true)
        _ = await fixture.undo()
        checks.expect(fixture.frame(0).width == 1920 && fixture.watchers.noLearn.isEmpty,
                      "Undoing a Tile keeps a newer choice to learn")
    }

    /// Every run of Tiles, taken back one at a time, leaves learning as each of them found it.
    @MainActor private static func learningFollowsEachUndo(_ checks: CheckList) async {
        for evenly in [[true, false], [true, false, true], [true, true, false, true], [false, true, true]] {
            let fixture = pair()
            defer { fixture.watchers.stop() }
            _ = await fixture.snap(0, to: Fixture.rect(0, 1280))
            var learned = [fixture.watchers.noLearn.isEmpty], tiled = true
            for even in evenly {
                tiled = await tile(fixture, evenly: even) && tiled
                learned.append(fixture.watchers.noLearn.isEmpty)
            }
            var undone: [Bool] = []
            for _ in evenly {
                tiled = await fixture.undo() && tiled
                undone.append(fixture.watchers.noLearn.isEmpty)
            }
            checks.expect(tiled && undone == learned.dropLast().reversed() && fixture.watchers.learningChoices.isEmpty
                              && fixture.watchers.watchers[fixture.key]?.learns == true,
                          "Undoing \(evenly.map { $0 ? "Tile Evenly" : "Tile" }.joined(separator: ", ")) leaves no choice behind")
        }
    }

    /// Remember Split between two Undos is the latest choice, and stays.
    @MainActor private static func choiceMadeBetweenUndosStays(_ checks: CheckList) async {
        for learns in [true, false] {
            let fixture = pair()
            defer { fixture.watchers.stop() }
            _ = await fixture.snap(0, to: Fixture.rect(0, 1280))
            for even in [learns, !learns] { _ = await tile(fixture, evenly: even) }
            _ = await fixture.undo()
            fixture.watchers.watch(fixture.windows.visible(), display: fixture.display, learns: learns)
            _ = await fixture.undo()
            checks.expect(fixture.watchers.noLearn.isEmpty == learns && fixture.frame(0).width == 1280,
                          "A choice \(learns ? "" : "not ")to learn made between two Undos stays")
        }
    }

    /// Tile Evenly on windows that are already even moves nothing, so one Undo takes back both.
    @MainActor private static func repeatedTileEvenlyIsNoNewerChoice(_ checks: CheckList) async {
        let fixture = pair()
        defer { fixture.watchers.stop() }
        _ = await fixture.snap(0, to: Fixture.rect(0, 1280))
        for _ in 0..<2 { _ = try? await fixture.executor.tile(.index(1), evenly: true, source: .automation) }
        let off = !fixture.watchers.noLearn.isEmpty
        _ = await fixture.undo()
        checks.expect(off && fixture.frame(0).width == 1280 && fixture.watchers.noLearn.isEmpty,
                      "Undo takes back a Tile Evenly that was pressed again with nothing left to move")
    }

    /// Moves the first window aside, then tiles, so the Tile always has something to undo.
    @MainActor private static func tile(_ fixture: Fixture, evenly: Bool) async -> Bool {
        _ = fixture.windows.write(fixture.windows.read(fixture.windows.windows[0])!.offsetBy(dx: 8, dy: 0), fixture.windows.windows[0], false)
        return (try? await fixture.executor.tile(.index(1), evenly: evenly, source: .automation))?.ok == true
    }

    @MainActor private static func evictedSplitComesBack(_ checks: CheckList) async {
        let fixture = pair()
        defer { fixture.watchers.stop() }
        let full = (0..<SplitMemory.capacity).map {
            VerifyClosePriority.split(["fixture.\($0)", "fixture.z"], widths: [1280, 2560], updated: Double($0), display: fixture.key)
        }
        fixture.model.settings.learnedSplits = full
        _ = await fixture.snap(0, to: Fixture.rect(0, 1280))
        let evicted = fixture.saved([0, 1]) != nil && fixture.model.settings.learnedSplits.first == full[1]
        _ = await fixture.undo()
        checks.expect(evicted && fixture.model.settings.learnedSplits == full,
                      "Undoing a snap brings back the split its learning pushed out")
    }

    @MainActor private static func rememberSplitLearnsAgain(_ checks: CheckList) async {
        let fixture = pair()
        defer { fixture.watchers.stop() }
        _ = await fixture.executor.execute(.tileEvenly(display: .index(1)), source: .automation)
        let evenly = !fixture.watchers.noLearn.isEmpty
        let remembered = await fixture.executor.execute(.rememberSplit(display: .index(1)), source: .automation)
        checks.expect(evenly && remembered.ok && fixture.saved([0, 1]) != nil && fixture.watchers.noLearn.isEmpty
                          && fixture.watchers.watchers[fixture.key]?.learns == true,
                      "Remember Split after Tile Evenly saves the split and lets the group learn again")
    }

    /// A slow Tile clears "don't learn" as it starts. A newer snap then stops it, with or without Remember Split between.
    @MainActor private static func stoppedTileTakesBackOnlyItsOwnChoice(_ checks: CheckList) async {
        for remembers in [true, false] {
            let windows = ClosePriorityFixture([
                ("fixture.a", Fixture.rect(0, 1500)), ("fixture.b", Fixture.rect(1500, 2340)), ("fixture.c", Fixture.rect(2400, 800)),
            ], frontToBack: [0, 1])
            let gate = Gate()
            let fixture = Fixture(windows, write: { frame, window, crossing in
                if window == windows.windows[1], frame.minX == 1200 { gate.pass() }
                return windows.write(frame, window, crossing)
            })
            defer { fixture.watchers.stop() }
            fixture.model.settings.splitRebalancesOnSnap = false
            fixture.model.settings.learnedSplits = [
                VerifyClosePriority.split(["fixture.a", "fixture.b"], widths: [1200, 2640], updated: 1, display: fixture.key),
            ]
            fixture.watchers.watch(windows.visible(), display: fixture.display, learns: false)
            gate.arm()
            let tile = Task { await fixture.executor.execute(.tileWindows(display: .index(1)), source: .automation) }
            await gate.waitUntilHolding()
            await eventually { fixture.frame(0).width == 1200 }
            let remembered = remembers
                ? await fixture.executor.execute(.rememberSplit(display: .index(1)), source: .automation).ok : true
            let saved = fixture.saved([0, 1])
            _ = await fixture.snap(2, to: Fixture.rect(2700, 800))
            gate.release()
            let stopped = await tile.value
            let snapUndone = await fixture.undo(), tileUndone = await fixture.undo()
            checks.expect(remembered && stopped.superseded == true && snapUndone && tileUndone && fixture.frame(0).width == 1500,
                          "A newer snap stops the Tile, and Undo takes back both")
            checks.expect(fixture.watchers.noLearn.isEmpty == remembers && fixture.saved([0, 1]) == saved,
                          remembers ? "Undoing a stopped Tile keeps a newer Remember Split"
                              : "Undoing a stopped Tile puts back the learning it cleared")
        }
    }
}
