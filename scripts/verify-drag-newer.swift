import AppKit
import os
import TesseraCore

/// What counts as picking a window up, what covers a tile, and what a waiting drop gives way to.
@MainActor
extension VerifyWindowDrags {
    static func pickedUpAndNewer(_ checks: CheckList) async {
        await filesAndText(checks)
        await slowWindowsAndLists(checks)
        await covers(checks)
        for snaps in [false, true] { await newerCommands(checks, snaps: snaps) }
        await handUntilClaimed(checks)
    }

    private static func pair(_ overlay: OverlayRows = OverlayRows()) -> ExecutorFixture {
        let windows = ClosePriorityFixture(Array(zip(apps, halves)), frontToBack: [0, 1])
        let f = Fixture(windows, rows: { overlay.rows + windows.windowServerRows() })
        f.model.settings.dragSnap.enabled = true
        f.watchers.watch(windows.visible(), display: f.display)
        return f
    }

    /// Picked up next to the other tile, so that even the shortest drag ends on it.
    private static func filesAndText(_ checks: CheckList) async {
        for distance in [5.0, 8, 30, 500] {
            let hand = DragHand(pair())
            await hand.press(at: CGPoint(x: 1918, y: 500))
            await hand.dragPointer(to: CGPoint(x: 1918 + distance, y: 500))
            await hand.letGo(at: CGPoint(x: 1918 + distance, y: 500))
            checks.expect(hand.previews == 0 && hand.results.isEmpty && same(hand.frames, halves),
                          "A file dragged \(Int(distance)) pt onto the other tile swaps nothing")
            hand.close()
        }
        let hand = DragHand(pair())
        await hand.press(at: CGPoint(x: 300, y: 800))
        for point in [CGPoint(x: 1700, y: 300), CGPoint(x: 2600, y: 200), CGPoint(x: 0, y: 500)] { await hand.dragPointer(to: point) }
        await hand.letGo(at: CGPoint(x: 0, y: 500))
        checks.expect(hand.previews == 0 && hand.results.isEmpty && same(hand.frames, halves), "Selecting text across tiles and to the edge does nothing")
        hand.close()
    }

    private static func slowWindowsAndLists(_ checks: CheckList) async {
        var hand = DragHand(pair())
        await hand.pickUp(briskly: true, lag: 0.2)
        await hand.carry(to: middle(halves[1]))
        await hand.letGo(at: middle(halves[1]))
        let swapped = same(hand.frames, [halves[1], halves[0]]), undone = await hand.f.undo()
        checks.expect(swapped && undone && same(hand.frames, halves), "A window lagging far behind the pointer swaps, and Undo is exact")
        hand.close()

        hand = DragHand(pair())
        hand.slowList.arm()
        await hand.press()
        await hand.slowList.waitUntilHolding()
        // The window has moved a little before the list is read, so where it stood then would be wrong.
        await hand.carry(to: CGPoint(x: 980, y: 990))
        hand.slowList.release()
        for x in stride(from: 1000, through: 2800, by: 300) { await hand.carry(to: CGPoint(x: x, y: 700)) }
        await hand.carry(to: middle(halves[1]))
        await hand.letGo(at: middle(halves[1]))
        checks.expect(hand.previews == 0 && hand.results.isEmpty && hand.f.frame(1) == halves[1], "A list read only once the drag had begun is not guessed from")
        hand.close()

        hand = DragHand(pair())
        let earlier = ProcessInfo.processInfo.systemUptime
        await hand.press()
        await hand.send(.leftMouseDragged, CGPoint(x: 1500, y: 700), happened: earlier)
        await hand.carry(to: CGPoint(x: 1500, y: 700))
        await hand.carry(to: middle(halves[1]))
        await hand.letGo(at: middle(halves[1]))
        checks.expect(hand.previews == 0 && hand.results.isEmpty, "Nor when it was the first movement that was held up")
        hand.close()

        hand = DragHand(pair())
        await hand.pickUp()
        await hand.carry(to: middle(halves[1]))
        let lit = hand.shown != nil
        await hand.send(.leftMouseDown, CGPoint(x: 3000, y: 100))
        try? await Task.sleep(for: .milliseconds(100))
        checks.expect(lit && hand.shown == nil, "The next press ends a drag whose release was lost, highlight and all")
        hand.close()
    }

    private static func covers(_ checks: CheckList) async {
        let point = CGPoint(x: 2800, y: 400), height: CGFloat = 1000
        let palette = CGRect(x: 2770, y: 380, width: 60, height: 40)
        var overlay = OverlayRows()
        overlay.add(palette, layer: 3, id: 9101, height: height)
        var hand = DragHand(pair(overlay))
        await hand.drag(to: point)
        checks.expect(hand.previews == 0 && hand.results.isEmpty && hand.f.frame(1) == halves[1], "A small palette over the tile covers it like any window")
        hand.close()

        if let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first {
            overlay = OverlayRows()
            overlay.add(CGRect(x: 0, y: 0, width: 3840, height: 1000), layer: 3, id: 9102, height: height, pid: dock.processIdentifier)
            hand = DragHand(pair(overlay))
            await hand.drag(to: point)
            checks.expect(same(hand.frames, [halves[1], halves[0]]), "Something macOS draws there itself covers nothing, whatever its level")
            hand.close()
        }

        // It appears after the tile is lit. Only the point of release counts.
        for (release, swaps) in [(CGPoint(x: 3300, y: 700), true), (point, false)] {
            overlay = OverlayRows()
            hand = DragHand(pair(overlay))
            await hand.pickUp()
            await hand.carry(to: swaps ? point : CGPoint(x: 3300, y: 700))
            overlay.add(palette, layer: 3, id: 9103, height: height)
            await hand.letGo(at: release)
            checks.expect(same(hand.frames, swaps ? [halves[1], halves[0]] : halves),
                          swaps ? "Released clear of it, the swap goes ahead" : "Released on it, nothing swaps")
            hand.close()
        }
    }

    private enum Newer: String, CaseIterable { case snap = "a newer snap", tile = "a Tile", undo = "Undo", escape = "Esc" }

    /// Each arrives while the drop waits for another button, and again once it waits only to write.
    private static func newerCommands(_ checks: CheckList, snaps: Bool) async {
        let usual = HandPause.anyButtonDown
        defer { HandPause.anyButtonDown = usual }
        let thirds = [Fixture.rect(0, 1280), Fixture.rect(1280, 1280), Fixture.rect(2560, 1280)]
        for newer in Newer.allCases {
            for writing in [false, true] {
                let held = OSAllocatedUnfairLock(initialState: false)
                HandPause.anyButtonDown = { writing && held.withLock { $0 } }
                let windows = ClosePriorityFixture(Array(zip(apps, thirds)), frontToBack: [0, 1, 2])
                let f = Fixture(windows)
                f.model.settings.dragSnap.enabled = true
                f.watchers.watch(windows.visible(), display: f.display)
                f.watchers.mouseDown = { !writing && held.withLock { $0 } }
                // Steps from before the drag, which nothing here may take back by mistake. They leave equal tiles, so what
                // comes next resizes nothing: a drop is never stopped just because the dragged window changed size.
                _ = await f.snap(2, to: Fixture.rect(2160, 1680))
                _ = await f.snap(2, to: thirds[2])
                // A snap that moves its window alone doesn't wait to write: a button pressed right then ends it.
                f.model.settings.splitRebalancesOnSnap = snaps && writing
                let start = windows.windows.indices.map { f.frame($0) }
                f.watchers.watch(windows.visible(), display: f.display)
                let hand = DragHand(f), target = snaps ? CGPoint(x: 0, y: 500) : middle(start[1])
                await hand.pickUp()
                await hand.carry(to: target)
                let dropped = f.frame(0), promised = hand.shown != nil
                held.withLock { $0 = true }
                let letting = Task { await hand.letGo(at: target) }
                try? await Task.sleep(for: .milliseconds(400))
                let waiting = f.frame(0) == dropped && hand.results.isEmpty
                var kept = true
                switch newer {
                case .snap:
                    _ = await f.executor.place(windows.windows[1], current: start[1], goal: CGRect(x: 1280, y: 0, width: 640, height: 500), batch: nil,
                                               destinationKey: f.key, source: .ring)
                case .tile: _ = await f.executor.execute(.tileEvenly(display: .index(1)), source: .hotkey)
                case .undo: kept = await f.undo()
                case .escape: hand.controller.escape()
                }
                let after = hand.frames
                held.withLock { $0 = false }
                await letting.value
                let claim = "\(newer.rawValue) made while \(snaps ? "an edge snap" : "a swap") waits \(writing ? "to write" : "for another button") wins"
                checks.expect(promised && waiting && kept && same(hand.frames, after) && hand.results.first?.superseded == true, claim)
                if newer == .undo {
                    let first = same(after, [dropped, start[1], start[2]]), again = await f.undo()
                    checks.expect(first && again && WindowService.matches(f.frame(2), Fixture.rect(2160, 1680)), "And that Undo took back the drop, leaving the step before it for the next")
                }
                hand.close()
            }
        }
    }

    private static func handUntilClaimed(_ checks: CheckList) async {
        let hand = DragHand(pair())
        let before = hand.f.watchers.mouseDown()
        await hand.pickUp()
        await hand.carry(to: middle(halves[1]))
        let during = hand.f.watchers.mouseDown()
        await hand.letGo(at: middle(halves[1]))
        checks.expect(!before && during && !hand.f.watchers.mouseDown(), "Automatic moves wait for the hand until its drop is claimed, whatever the button says")
        hand.close()
    }
}
