import AppKit
import os
import TesseraCore

/// Swap and Drag to snap, from the first movement to Undo.
@MainActor
enum VerifyWindowDrags {
    typealias Fixture = ExecutorFixture
    static let apps = ["fixture.browser", "fixture.editor", "fixture.chat"]
    /// 60 and 40 percent of the display.
    static let split = [Fixture.rect(0, 2300), Fixture.rect(2300, 1540)]

    static func run() async throws {
        let usual = SystemTiling.current
        SystemTiling.current = { .off }
        defer { SystemTiling.current = usual }
        let checks = CheckList()
        await swapAndUndo(checks)
        await refusedSizes(checks)
        await refusedMoves(checks)
        await notASwap(checks)
        await worksWithoutAutomaticTiling(checks)
        await snapAndUndo(checks)
        await sharedEdge(checks)
        await cancelled(checks)
        await waitsForTheHand(checks)
        await costsNothing(checks)
        await reviewed(checks)
        await pickedUpAndNewer(checks)
        await lastRound(checks)
        await calledOffRecovery(checks)
        await dropsDuringAFill(checks)
        try checks.finish()
    }

    static func fixture(_ frames: [CGRect], minimumWidths: [Int: CGFloat] = [:], secondDisplay: Bool = false, tiled: Bool = true,
                                read: (@Sendable (WindowRef) -> CGRect?)? = nil, write: Fixture.Write? = nil) -> (ClosePriorityFixture, ExecutorFixture) {
        let windows = ClosePriorityFixture(Array(zip(apps, frames)), frontToBack: Array(frames.indices), minimumWidths: minimumWidths)
        let f = Fixture(windows, secondDisplay: secondDisplay, read: read, write: write)
        if tiled { f.watchers.watch(windows.visible(), display: f.display) }
        return (windows, f)
    }

    static func same(_ a: [CGRect], _ b: [CGRect]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { WindowService.matches($0, $1) } }
    static func middle(_ frame: CGRect) -> CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    private static func swapAndUndo(_ checks: CheckList) async {
        let (_, f) = fixture(split)
        let usable = f.windows.usable, key = SplitKey(display: f.key, bundleIDs: Array(apps.prefix(2)))
        let saved = LearnedSplit(key: key, slots: zip(apps, split).map { Slot(bundleID: $0, rect: UnitRect($1, in: usable)) },
                                 updated: Date(timeIntervalSince1970: 1), gap: 0, usableSize: usable.size)
        f.model.settings.learnedSplits = [saved]
        f.watchers.watch(f.windows.visible(), display: f.display)
        let hand = DragHand(f)
        defer { hand.close() }
        await hand.pickUp()
        await hand.carry(to: middle(split[1]))
        checks.expect(hand.shown?.frame == split[1] && hand.shown?.neighbourGoals == [split[0]]
                      && hand.shown?.label?.contains("Swap with") == true, "Over another tile, both destinations show before the drop")
        checks.expect(same([f.frame(1)], [split[1]]), "Nothing of Tessera's moves while the button is down")
        await hand.letGo(at: middle(split[1]))
        checks.expect(same(hand.frames, [split[1], split[0]]) && hand.results.first?.ok == true, "Dropped on another tile, the two trade whole places")
        checks.expect(hand.shown == nil, "The highlight goes when the button comes up")
        let watched = f.watchers.watchers[f.key]?.settledGroup.group ?? []
        checks.expect(watched.count == 2 && watched.allSatisfy { entry in WindowService.matches(entry.frame, entry.window == f.windows.windows[0] ? split[1] : split[0]) },
                      "The group is watched in its new order")
        checks.expect(f.saved([0, 1])?.slots.map(\.bundleID) == [apps[1], apps[0]], "The saved split has the new order")
        if case let .swapped(_, _, adjusted)? = hand.events.last?.kind { checks.expect(!adjusted && hand.events.last?.source == .hand, "What Just Happened? has the swap") }
        else { checks.expect(false, "What Just Happened? has the swap") }
        let undone = await f.undo()
        checks.expect(undone && same(hand.frames, split), "One Undo puts both back where they were before the drag")
        checks.expect(f.saved([0, 1]) == saved, "Undo gives the saved split back too")
        let again = await f.undo()
        checks.expect(!again, "The swap was a single undo step")
    }

    private static func refusedSizes(_ checks: CheckList) async {
        // The browser won't go below 1600 pt, wider than the place it is dropped on.
        let row = [Fixture.rect(0, 1600), Fixture.rect(1600, 1000), Fixture.rect(2600, 1240)]
        var (_, f) = fixture(row, minimumWidths: [0: 1600])
        var hand = DragHand(f)
        await hand.drag(to: middle(row[1]))
        let landed = hand.frames
        checks.expect(landed[0].width == 1600 && landed[1].minX == 0 && landed[1].maxX == landed[0].minX && landed[0].maxX == landed[2].minX
                      && landed[2].maxX == 3840, "A window that keeps a larger size still swaps, and the tiles close up around it")
        if case let .swapped(_, _, adjusted)? = hand.events.last?.kind { checks.expect(adjusted, "And the explanation says so") }
        else { checks.expect(false, "And the explanation says so") }
        let undone = await f.undo()
        checks.expect(undone && same(hand.frames, row), "Undo puts the whole row back")
        hand.close()

        (_, f) = fixture(split, minimumWidths: [0: 2300, 1: 1540])
        f.model.settings.snapSeconds = 0
        // Too wide for the place, and the other can't shrink to give way.
        let first = f.windows.windows[0].windowID!
        f.windows.state.withLock { $0.minimumWidths[first] = 3000 }
        hand = DragHand(f)
        await hand.drag(to: middle(split[1]))
        checks.expect(!hand.results.isEmpty && hand.results[0].ok == false && hand.results[0].message?.contains("don’t fit") == true,
                      "When it can't work, the person hears why")
        checks.expect(WindowService.matches(f.frame(1), split[1]) && f.frame(0).minX == 0, "And both windows go back")
        if case .stopped(.swap, .failed)? = hand.events.last?.kind { checks.expect(true, "A swap that failed is explained") }
        else { checks.expect(false, "A swap that failed is explained") }
        hand.close()
    }

    private static func refusedMoves(_ checks: CheckList) async {
        let refusing = OSAllocatedUnfairLock(initialState: true)
        let windows = ClosePriorityFixture(Array(zip(apps, split)), frontToBack: [0, 1])
        let other = windows.windows[1]
        let f = Fixture(windows, write: { goal, window, crossing in
            window == other && refusing.withLock({ $0 }) ? false : windows.write(goal, window, crossing)
        })
        f.watchers.watch(windows.visible(), display: f.display)
        let hand = DragHand(f)
        defer { hand.close() }
        await hand.drag(to: middle(split[1]))
        checks.expect(same(hand.frames, split) && hand.results.first?.message?.contains("both are back") == true,
                      "When the other app refuses to move, both are back where they were before the drag")
        let undone = await f.undo()
        checks.expect(!undone, "A swap that was taken back leaves nothing to undo")
    }

    private static func notASwap(_ checks: CheckList) async {
        var (_, f) = fixture([Fixture.rect(0, 1280), Fixture.rect(1280, 1280), Fixture.rect(2560, 1280)])
        var hand = DragHand(f)
        await hand.pickUp()
        await hand.carry(to: CGPoint(x: 1900, y: 500))
        await hand.carry(to: CGPoint(x: 700, y: 400))
        let dropped = f.frame(0)
        await hand.letGo(at: CGPoint(x: 700, y: 400))
        checks.expect(hand.previews == 1 && hand.results.isEmpty && f.frame(0) == dropped && f.frame(1).minX == 1280,
                      "Passing over a tile and letting go elsewhere leaves the window where it was dropped")
        hand.close()

        (_, f) = fixture(split)
        hand = DragHand(f)
        // The right edge, dragged over the other window.
        await hand.press(at: CGPoint(x: 2298, y: 500))
        for step in 1...12 {
            hand.place(Fixture.rect(0, 2300 + CGFloat(step) * 40), of: 0)
            await hand.send(.leftMouseDragged, CGPoint(x: 2298 + step * 40, y: 500))
            try? await Task.sleep(for: .milliseconds(20))
        }
        await hand.letGo(at: CGPoint(x: 2778, y: 500))
        checks.expect(hand.previews == 0 && hand.results.isEmpty && f.frame(0).width == 2780 && f.frame(1) == split[1], "Dragging an edge is never a swap")
        hand.close()

        let loose = [CGRect(x: 100, y: 100, width: 900, height: 600), CGRect(x: 2000, y: 200, width: 900, height: 600)]
        (_, f) = fixture(loose, tiled: false)
        hand = DragHand(f)
        await hand.drag(to: middle(loose[1]))
        checks.expect(hand.previews == 0 && hand.results.isEmpty, "Windows that only happen not to overlap don't swap")
        hand.close()
    }

    private static func worksWithoutAutomaticTiling(_ checks: CheckList) async {
        let (_, f) = fixture(split, tiled: false)
        f.model.settings.learnSplits = false
        let hand = DragHand(f)
        defer { hand.close() }
        await hand.drag(to: middle(split[1]))
        checks.expect(same(hand.frames, [split[1], split[0]]) && f.model.settings.learnedSplits.isEmpty,
                      "With automatic tiling off, dropping one tile on another still swaps them and saves nothing")
        let undone = await f.undo()
        checks.expect(undone && same(hand.frames, split), "And Undo puts both back")
    }

    private static let loose = CGRect(x: 1200, y: 200, width: 1400, height: 600)

    private static func snapAndUndo(_ checks: CheckList) async {
        var (_, f) = fixture([loose], tiled: false)
        f.model.settings.dragSnap.enabled = true
        var hand = DragHand(f)
        for (point, goal, name) in [(CGPoint(x: 0, y: 500), Fixture.rect(0, 1920), "left edge"),
                                    (CGPoint(x: 3839, y: 500), Fixture.rect(1920, 1920), "right edge"),
                                    (CGPoint(x: 3839, y: 990), CGRect(x: 1920, y: 500, width: 1920, height: 500), "top right corner"),
                                    (CGPoint(x: 1900, y: 1000), f.windows.usable, "top edge")] {
            hand.place(loose, of: 0)
            await hand.pickUp()
            await hand.carry(to: point)
            let shown = hand.shown?.frame
            await hand.letGo(at: point)
            checks.expect(shown == goal && WindowService.matches(f.frame(0), goal), "The \(name) shows its place, then snaps to it")
            let undone = await f.undo()
            checks.expect(undone && WindowService.matches(f.frame(0), loose), "Undo goes back to before the drag, not to where it was dropped")
        }
        if case .snapped? = hand.events.last(where: { $0.source == .hand })?.kind { checks.expect(true, "What Just Happened? has the snap") }
        else { checks.expect(false, "What Just Happened? has the snap") }
        hand.close()

        // Dragged out of its own tile: the neighbour makes room as it does for a Ring snap.
        (_, f) = fixture(split)
        f.model.settings.dragSnap.enabled = true
        hand = DragHand(f)
        await hand.pickUp()
        await hand.carry(to: CGPoint(x: 0, y: 500))
        let promised = hand.shown
        await hand.letGo(at: CGPoint(x: 0, y: 500))
        checks.expect(same(hand.frames, [Fixture.rect(0, 1920), Fixture.rect(1920, 1920)]), "An edge snap rebalances the neighbour")
        checks.expect(same(promised?.neighbourGoals ?? [], [f.frame(1)]), "And its preview showed where the neighbour went")
        let undone = await f.undo()
        checks.expect(undone && same(hand.frames, split), "One Undo puts the window and its neighbour back")
        hand.close()

        (_, f) = fixture([loose], minimumWidths: [0: 2500], tiled: false)
        f.model.settings.dragSnap.enabled = true
        hand = DragHand(f)
        await hand.drag(to: CGPoint(x: 3839, y: 500))
        checks.expect(f.frame(0).maxX == 3840 && f.frame(0).width == 2500 && hand.results.first?.message?.contains("minimum size") == true,
                      "A minimum size is kept against the edge it was dropped on")
        hand.close()
    }

    private static func sharedEdge(_ checks: CheckList) async {
        let (_, f) = fixture([loose], secondDisplay: true, tiled: false)
        f.model.settings.dragSnap.enabled = true
        f.model.settings.dragSnap.sharedEdgePause = 0.4
        let hand = DragHand(f)
        defer { hand.close() }
        await hand.pickUp()
        for x in stride(from: 3700, through: 4000, by: 25) { await hand.carry(to: CGPoint(x: x, y: 500)) }
        await hand.letGo(at: CGPoint(x: 4000, y: 500))
        checks.expect(hand.previews == 0 && hand.results.isEmpty, "Crossing to the next display never snaps")
        hand.place(loose, of: 0)
        await hand.pickUp()
        await hand.carry(to: CGPoint(x: 3835, y: 500))
        let early = hand.shown
        await eventually { hand.shown != nil }
        await hand.letGo(at: CGPoint(x: 3835, y: 500))
        checks.expect(early == nil && WindowService.matches(f.frame(0), Fixture.rect(1920, 1920)), "Resting there for the pause does")
    }

    private static func cancelled(_ checks: CheckList) async {
        func check(_ claim: String, secondDisplay: Bool = false, losing: Bool = false, _ interrupt: (DragHand) async -> Void) async {
            let (_, f) = fixture(split, secondDisplay: secondDisplay)
            f.model.settings.dragSnap.enabled = true
            let hand = DragHand(f)
            await hand.pickUp()
            await hand.carry(to: middle(split[1]))
            let dropped = f.frame(0), promised = hand.shown != nil
            await interrupt(hand)
            await hand.letGo(at: middle(split[1]), losing: losing)
            if losing { await eventually { hand.shown == nil } }
            checks.expect(promised && f.frame(0) == dropped && f.frame(1) == split[1] && hand.shown == nil, claim)
            f.watchers.attendance = .live
            hand.close()
        }
        await check("Esc cancels, and nothing moves") { hand in
            hand.controller.escape()
            await eventually { hand.shown == nil }
        }
        await check("A lost mouse-up moves nothing, and the highlight goes", losing: true) { _ in }
        await check("Another Space moves nothing") { $0.f.space.withLock { $0 = 2 } }
        await check("A display unplugged mid-drag moves nothing", secondDisplay: true) { $0.f.unplugSecond() }
        await check("A locked Mac moves nothing") { $0.f.watchers.attendance = .init(isAway: { true }, idleSeconds: { 0 }) }
        await check("An app excluded meanwhile is left alone") { $0.f.model.settings.excludedBundleIDs = [apps[0]] }
        await check("The Ring opening moves nothing") { $0.isAllowed = false }

        for (name, prepare) in [("An excluded app", { (hand: DragHand) in hand.f.model.settings.excludedBundleIDs = [apps[0]] }),
                                ("An app that doesn't answer, a sheet or a full-screen window", { $0.answers = false })] {
            let (_, f) = fixture(split)
            f.model.settings.dragSnap.enabled = true
            let hand = DragHand(f)
            prepare(hand)
            await hand.drag(to: middle(split[1]))
            await hand.drag(to: CGPoint(x: 0, y: 500))
            checks.expect(hand.previews == 0 && hand.results.isEmpty && f.frame(1) == split[1], "\(name) drags as it always did")
            hand.close()
        }
    }
}
