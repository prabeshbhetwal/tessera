import AppKit
import os
import TesseraCore

/// ⌃⌥⇧Z puts back what Undo took away, and nothing on top of newer work (PRO-202). Refusals, Spaces, displays and quick
/// presses are in `verify-redo-limits.swift`, steps finished later and closed windows in `verify-redo-presses.swift`, what it must never do in `verify-redo-care.swift`, which step comes next in
/// `verify-redo-steps.swift`, and layouts and desks in `verify-redo-layouts.swift`.
@MainActor
enum VerifyRedo {
    typealias Fixture = ExecutorFixture
    static let halves = [Fixture.rect(0, 1920), Fixture.rect(1920, 1920)]

    static func run() async throws {
        let checks = CheckList()
        await partialUndo(checks)
        await skippedUndo(checks)
        await undoRedoUndo(checks)
        await severalSteps(checks)
        await newMovesClearIt(checks)
        await aHandMoveClearsIt(checks)
        await aSettingsEditStays(checks)
        await tilesAndFills(checks)
        await swapsAndEdgeSnaps(checks)
        await aStoppedGlide(checks)
        await limits(checks)
        await presses(checks)
        await care(checks)
        await steps(checks)
        await layouts(checks)
        try checks.finish()
    }

    /// Two apps side by side, watched as a tiled group. A balanced snap of either moves both and learns a split.
    static func pair(_ frames: [CGRect] = halves, minimumWidths: [Int: CGFloat] = [:], secondDisplay: Bool = false,
                     read: ((ClosePriorityFixture) -> @Sendable (WindowRef) -> CGRect?)? = nil,
                     write: ((ClosePriorityFixture) -> Fixture.Write)? = nil) -> Fixture {
        let windows = ClosePriorityFixture([("fixture.a", frames[0]), ("fixture.b", frames[1])], frontToBack: [0, 1],
                                           minimumWidths: minimumWidths)
        let f = Fixture(windows, secondDisplay: secondDisplay, read: read?(windows), write: write?(windows))
        f.watchers.watch(windows.visible(), display: f.display)
        return f
    }

    static func frames(_ f: Fixture) -> [CGRect] { f.windows.windows.indices.map(f.frame) }

    /// What ⌃⌥⇧Z says, through the path every input takes.
    static func redo(_ f: Fixture) async -> CommandResult { await f.executor.execute(.redo, source: .hotkey) }

    private static func partialUndo(_ checks: CheckList) async {
        let f = pair()
        defer { f.watchers.stop() }
        let window = f.windows.windows[0], goal = Fixture.rect(0, 1280)
        _ = await f.service.apply(goal, to: window, primaryHeight: 1000, crossingDisplays: false)
        f.windows.state.withLock { $0.maximumWidth = 1500 }
        let first = await f.service.undoLast()
        checks.expect(!first.restored && f.frame(0).width == 1500, "A partial Undo stays available")
        f.windows.state.withLock { $0.maximumWidth = .infinity }
        let retry = await f.service.undoLast()
        checks.expect(retry.restored && f.frame(0) == halves[0], "Retry reaches the original frame")
        _ = await f.service.redoLast(excluding: [])
        checks.expect(f.frame(0) == goal, "Redo returns to the frame before the first Undo attempt")
    }

    private static func skippedUndo(_ checks: CheckList) async {
        let f = pair()
        defer { f.watchers.stop() }
        let excluded: Set<String> = ["fixture.b"]
        let first = Fixture.rect(0, 1280), second = Fixture.rect(2560, 1280)
        for (window, goal) in zip(f.windows.windows, [first, second]) {
            _ = await f.service.apply(goal, to: window, primaryHeight: 1000, crossingDisplays: false)
        }
        let marker = await f.service.latestUndoMarker
        let card = await f.service.undoLast(excluding: excluded, expectedMarker: marker)
        checks.expect(!card.restored && frames(f) == [first, second], "A card cannot undo an earlier eligible step")
        _ = await f.service.undoLast(excluding: excluded)
        let available = await f.service.hasUndoSteps(excluding: excluded)
        checks.expect(!available && frames(f) == [halves[0], second], "Undo skips exclusions and disables when only those remain")
        _ = await f.service.redoLast(excluding: excluded)
        checks.expect(frames(f) == [first, second], "The skipped step leaves the earlier move redoable")
        _ = await f.service.undoLast(excluding: excluded)
        _ = await f.service.undoLast()
        checks.expect(frames(f) == halves, "Lifting the exclusion makes the untouched step available again")
    }

    private static func undoRedoUndo(_ checks: CheckList) async {
        let f = pair()
        defer { f.watchers.stop() }
        var kinds: [HelpEventKind] = []
        f.executor.onEvent = { kinds.append($0.kind) }
        let early = await redo(f)
        checks.expect(!(await f.executor.canRedo()) && !early.ok && early.message == "Nothing to redo" && kinds.isEmpty,
                      "Before any Undo there is nothing to redo, and that is all it says")
        _ = await f.snap(0, to: Fixture.rect(0, 1280))
        let snapped = frames(f), learned = f.saved([0, 1])
        let undone = await f.undo()
        checks.expect(undone && frames(f) == halves && f.saved([0, 1]) == nil && learned != nil, "Undo takes back the snap and its split")
        let could = await f.executor.canRedo(), redone = await redo(f)
        checks.expect(could && redone.ok && redone.message == nil && frames(f) == snapped && f.saved([0, 1]) == learned,
                      "Redo brings back both windows and the learned split")
        checks.expect(kinds.last == .redone(windows: 2), "What Just Happened? says that Redo moved two windows")
        checks.expect(!(await f.executor.canRedo()), "A redone step can't be redone twice")
        try? await Task.sleep(for: .milliseconds(1200))
        checks.expect(frames(f) == snapped && f.saved([0, 1]) == learned, "Automatic tiling leaves the redone windows alone")
        let again = await f.undo()
        checks.expect(again && frames(f) == halves && f.saved([0, 1]) == nil, "Undo takes a redone step back again, split included")
        let twice = await redo(f)
        checks.expect(twice.ok && frames(f) == snapped && f.saved([0, 1]) == learned, "And Redo brings it back again")
    }

    private static func severalSteps(_ checks: CheckList) async {
        let f = pair()
        defer { f.watchers.stop() }
        var states = [(frames(f), f.saved([0, 1]))]
        for width: CGFloat in [1280, 2560, 960] {
            _ = await f.snap(0, to: Fixture.rect(0, width))
            states.append((frames(f), f.saved([0, 1])))
        }
        func isAt(_ index: Int) -> Bool { frames(f) == states[index].0 && f.saved([0, 1]) == states[index].1 }
        var inOrder = true
        for index in [2, 1, 0] { _ = await f.undo(); inOrder = inOrder && isAt(index) }
        for index in [1, 2, 3] { _ = await redo(f); inOrder = inOrder && isAt(index) }
        let end = await redo(f)
        checks.expect(inOrder && !end.ok && end.message == "Nothing to redo", "Three Undos are redone one by one, in order")
        for index in [2, 1] { _ = await f.undo(); inOrder = inOrder && isAt(index) }
        _ = await redo(f)
        checks.expect(inOrder && isAt(2), "Undo and Redo can take turns partway")
    }

    private static func newMovesClearIt(_ checks: CheckList) async {
        for automatic in [false, true] {
            let f = pair()
            defer { f.watchers.stop() }
            _ = await f.snap(0, to: Fixture.rect(0, 1280))
            _ = await f.undo()
            if automatic {
                _ = await f.service.moveTogether([(f.windows.windows[0], Fixture.rect(0, 960)), (f.windows.windows[1], Fixture.rect(960, 2880))],
                                                 primaryHeight: 1000, duration: 0)
            } else { _ = await f.snap(1, to: Fixture.rect(960, 2880)) }
            let newer = frames(f), refused = await redo(f)
            checks.expect(!(await f.executor.canRedo()) && refused.message == "Nothing to redo" && frames(f) == newer && newer != halves,
                          "\(automatic ? "Automatic tiling" : "A new snap") clears Redo")
            _ = await f.undo()
            checks.expect(frames(f) == halves, "And Undo still takes that newer move back")
        }
        // The windows undone still stand where Undo left them, so only the command itself can say it is newer.
        let apart = pair([Fixture.rect(0, 1920), Fixture.rect(3840, 1920)], secondDisplay: true)
        defer { apart.watchers.stop() }
        func move(_ index: Int, to goal: CGRect) async {
            _ = await apart.service.apply(goal, to: apart.windows.windows[index], primaryHeight: 1000, crossingDisplays: false, duration: 0)
        }
        await move(0, to: Fixture.rect(0, 1280))
        _ = await apart.undo()
        let couldRedo = await apart.executor.canRedo()
        await move(1, to: Fixture.rect(3840, 2560))
        let stood = frames(apart), refused = await redo(apart)
        checks.expect(couldRedo && refused.message == "Nothing to redo" && frames(apart) == stood && stood[1].width == 2560,
                      "Moving a window the undone step never touched clears Redo too")
        let f = pair()
        defer { f.watchers.stop() }
        _ = await f.snap(0, to: Fixture.rect(0, 1280))
        let snapped = frames(f)
        _ = await f.undo()
        _ = await f.executor.execute(.explain, source: .menu)
        _ = await f.executor.execute(.listDisplays, source: .automation)
        checks.expect((await redo(f)).ok && frames(f) == snapped, "A command that moves nothing keeps Redo")
    }

    private static func aHandMoveClearsIt(_ checks: CheckList) async {
        for index in [0, 1] {
            let f = pair()
            defer { f.watchers.stop() }
            _ = await f.snap(0, to: Fixture.rect(0, 1280))
            _ = await f.snap(0, to: Fixture.rect(0, 960))
            _ = await f.undo()
            _ = await f.undo()
            VerifySnapFollowing.set(f, index, to: halves[index].offsetBy(dx: 40, dy: 0))
            let moved = frames(f), learning = f.model.settings.learnedSplits
            let refused = await redo(f)
            checks.expect(refused.message == "Nothing to redo" && frames(f) == moved && f.model.settings.learnedSplits == learning,
                          "Moving window \(index + 1) by hand clears Redo, and nothing moves")
            VerifySnapFollowing.set(f, index, to: halves[index])
            checks.expect(!(await f.executor.canRedo()), "Putting it back by hand doesn't bring Redo back")
        }
        let windows = ClosePriorityFixture([("fixture.a", halves[0]), ("fixture.b", halves[1]), ("fixture.other", Fixture.rect(100, 700))],
                                           frontToBack: [0, 1])
        let f = Fixture(windows)
        defer { f.watchers.stop() }
        f.watchers.watch(windows.visible(), display: f.display)
        _ = await f.snap(0, to: Fixture.rect(0, 1280))
        _ = await f.undo()
        VerifySnapFollowing.set(f, 2, to: Fixture.rect(900, 700))
        checks.expect((await redo(f)).ok && f.frame(0).width == 1280, "Moving a window that wasn't involved keeps Redo")
    }

    private static func aSettingsEditStays(_ checks: CheckList) async {
        let f = pair()
        defer { f.watchers.stop() }
        _ = await f.snap(0, to: Fixture.rect(0, 1280))
        _ = await f.undo()
        let edited = VerifyClosePriority.split(["fixture.a", "fixture.b"], widths: [1000, 2840], updated: 9, display: f.key)
        f.model.settings.learnedSplits = [edited]
        let redone = await redo(f)
        checks.expect(redone.ok && f.frame(0).width == 1280 && f.model.settings.learnedSplits == [edited],
                      "A split saved since the Undo stays when Redo moves the windows")
    }

    private static func tilesAndFills(_ checks: CheckList) async {
        let loose = [Fixture.rect(100, 900), Fixture.rect(1500, 1200)]
        let f = pair(loose)
        defer { f.watchers.stop() }
        for evenly in [false, true] {
            _ = try? await f.executor.tile(.index(1), evenly: evenly, source: .automation)
            let tiled = frames(f), paused = f.watchers.workspaceStore[f.origin]?.focusPaused, group = f.watchers.watchers[f.key]?.watched.count
            _ = await f.undo()
            let back = frames(f), redone = await redo(f)
            checks.expect(tiled != loose && back == loose && redone.ok && frames(f) == tiled
                              && f.watchers.workspaceStore[f.origin]?.focusPaused == paused,
                          "Redo brings back a \(evenly ? "Tile Evenly" : "Tile")")
            await eventually { f.watchers.watchers[f.key]?.watched.count == group }
            checks.expect(f.watchers.watchers[f.key]?.watched.count == group, "And its windows are a group again")
            _ = await f.undo()
        }

        let windows = ClosePriorityFixture((0..<3).map { ("fixture.\($0)", Fixture.rect(CGFloat($0) * 1280, 1280)) }, frontToBack: [0, 1, 2])
        let g = Fixture(windows)
        defer { g.watchers.stop() }
        g.watchers.watch(windows.visible(), display: g.display)
        let before = [0, 2].map(g.frame)
        windows.remove(1)
        g.watchers.watchers[g.key]?.handle(kAXUIElementDestroyedNotification, element: windows.windows[1].element)
        await eventually { [0, 2].map(g.frame) != before && g.watchers.pendingFills[g.key] == nil }
        let filled = [0, 2].map(g.frame)
        _ = await g.undo()
        let emptied = [0, 2].map(g.frame) == before
        let redone = await redo(g)
        checks.expect(filled != before && emptied && redone.ok && [0, 2].map(g.frame) == filled, "Redo fills a closed window's space again")
    }

    private static func swapsAndEdgeSnaps(_ checks: CheckList) async {
        let usual = SystemTiling.current
        SystemTiling.current = { .off }
        defer { SystemTiling.current = usual }
        let split = VerifyWindowDrags.split
        for (name, point) in [("two swapped windows", VerifyWindowDrags.middle(split[1])), ("an edge snap", CGPoint(x: 3839, y: 500))] {
            let f = pair(split)
            f.model.settings.dragSnap.enabled = true
            let hand = DragHand(f)
            await hand.drag(to: point)
            let dropped = frames(f), learned = f.model.settings.learnedSplits
            _ = await f.undo()
            let back = frames(f), redone = await redo(f)
            checks.expect(hand.results.map(\.ok) == [true] && back == split && dropped != split && redone.ok && frames(f) == dropped
                              && f.model.settings.learnedSplits.map(\.slots) == learned.map(\.slots), "Redo brings back \(name)")
            hand.close()
        }
    }

    /// Undo catches a window partway; Redo sends it all the way.
    private static func aStoppedGlide(_ checks: CheckList) async {
        let f = pair()
        defer { f.watchers.stop() }
        f.model.settings.snapSeconds = 1
        let snap = Task { await f.snap(0, to: Fixture.rect(0, 1280)) }
        await eventually { f.frame(0).width < 1800 }
        _ = await f.undo()
        _ = await snap.value
        let back = frames(f)
        f.model.settings.snapSeconds = 0
        let redone = await redo(f)
        checks.expect(back == halves && redone.ok && f.frame(0) == Fixture.rect(0, 1280),
                      "Redo finishes a glide that Undo stopped partway")
    }
}
