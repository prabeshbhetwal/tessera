import AppKit
import os
import TesseraCore

/// The third review of dragging.
@MainActor
extension VerifyWindowDrags {
    static func lastRound(_ checks: CheckList) async {
        await undoAfterANudge(checks)
        await calledOffWhileReading(checks)
        await closedTarget(checks)
        await fastClicks(checks)
        await eventsWithoutATime(checks)
        await optionHeld(checks)
    }

    private static func tiles() -> (ClosePriorityFixture, ExecutorFixture) {
        let windows = ClosePriorityFixture(Array(zip(apps, halves)), frontToBack: [0, 1])
        let f = Fixture(windows)
        f.model.settings.dragSnap.enabled = true
        f.watchers.watch(windows.visible(), display: f.display)
        return (windows, f)
    }

    /// Nudged off its slot and let go, then dragged again before the watcher has taken the nudge in.
    private static func undoAfterANudge(_ checks: CheckList) async {
        for snaps in [false, true] {
            let (_, f) = tiles()
            await eventually { f.watchers.watchers[f.key]?.baselineTask == nil }
            let nudged = halves[0].offsetBy(dx: 10, dy: -8)
            VerifySnapFollowing.set(f, 0, to: nudged)
            let hand = DragHand(f), target = snaps ? CGPoint(x: 3839, y: 500) : middle(halves[1])
            await hand.drag(to: target)
            let moved = WindowService.matches(f.frame(0), halves[1]) && (snaps || WindowService.matches(f.frame(1), halves[0]))
            let undone = await f.undo()
            checks.expect(moved && undone && same(hand.frames, [nudged, halves[1]]),
                          "Undo of \(snaps ? "an edge snap" : "a swap") goes back to where the window was picked up, not to an older place")
            hand.close()
        }
        let (windows, f) = tiles()
        await eventually { f.watchers.watchers[f.key]?.baselineTask == nil }
        let nudged = halves[0].offsetBy(dx: 10, dy: -8), first = windows.windows[0].windowID!
        VerifySnapFollowing.set(f, 0, to: nudged)
        windows.state.withLock { $0.minimumWidths[first] = 3000 }
        let hand = DragHand(f)
        await hand.pickUp()
        await hand.carry(to: middle(halves[1]))
        windows.state.withLock { $0.minimumWidths[windows.windows[1].windowID!] = 1920 }
        await hand.letGo(at: middle(halves[1]))
        checks.expect(hand.results.first?.ok == false && f.frame(0).origin == nudged.origin, "And so does a swap that can't work")
        hand.close()
    }

    /// The drop is reading its neighbours when a newer snap, already holding its ticket, calls it off.
    private static func calledOffWhileReading(_ checks: CheckList) async {
        do {
            let gate = Gate(), windows = ClosePriorityFixture(Array(zip(apps, halves)), frontToBack: [0, 1]), neighbour = windows.windows[1]
            let f = Fixture(windows, read: { window in
                if window == neighbour { gate.pass() }
                return windows.read(window)
            })
            f.model.settings.dragSnap.enabled = true
            f.watchers.watch(windows.visible(), display: f.display)
            let hand = DragHand(f), edge = CGPoint(x: 3839, y: 500), goal = CGRect(x: 0, y: 0, width: 1920, height: 500)
            await hand.pickUp()
            await hand.carry(to: edge)
            gate.arm()
            let letting = Task { await hand.letGo(at: edge) }
            await gate.waitUntilHolding()
            let newer = Task { await f.snap(1, to: goal) }
            try? await Task.sleep(for: .milliseconds(100))
            gate.release()
            let result = await newer.value
            await letting.value
            checks.expect(result.landed != nil && WindowService.matches(f.frame(1), goal) && hand.results.first?.superseded == true,
                          "A drop called off while it reads its neighbours leaves the newer snap to land")
            hand.close()
        }

        let held = OSAllocatedUnfairLock(initialState: true), (_, f) = tiles()
        f.watchers.mouseDown = { held.withLock { $0 } }
        let hand = DragHand(f)
        await hand.pickUp()
        await hand.carry(to: middle(halves[1]))
        let letting = Task { await hand.letGo(at: middle(halves[1])) }
        await eventually { f.executor.windowDrop != nil }
        // The fixture has no front window to move, but the shortcut was still the newer word.
        _ = await f.executor.execute(.apply(.action(.leftHalf), display: .index(1)), source: .hotkey)
        held.withLock { $0 = false }
        await letting.value
        checks.expect(hand.results.first?.superseded == true && f.frame(1) == halves[1], "A shortcut calls the drop off as it starts")
        hand.close()
    }

    private static func closedTarget(_ checks: CheckList) async {
        // Behind the other tile until that closes.
        let behind = CGRect(x: 2000, y: 100, width: 1700, height: 800)
        let windows = ClosePriorityFixture(Array(zip(apps, halves + [behind])), frontToBack: [0, 1, 2])
        let f = Fixture(windows)
        f.watchers.watch(Array(zip(windows.windows, halves)).map { (window: $0, frame: $1) }, display: f.display)
        let hand = DragHand(f)
        await hand.pickUp()
        await hand.carry(to: middle(halves[1]))
        let lit = hand.shown != nil
        _ = windows.state.withLock { $0.frontToBack.remove(at: 1) }
        await hand.letGo(at: middle(halves[1]))
        let message = hand.results.first?.message ?? ""
        checks.expect(lit && message.contains("the windows there changed") && !message.contains("is over"),
                      "A target that has just closed isn't said to be covered by what was behind it")
        hand.close()
    }

    private static func fastClicks(_ checks: CheckList) async {
        let (_, f) = tiles()
        let hand = DragHand(f)
        hand.slowList.arm()
        await hand.press(at: CGPoint(x: 100, y: 100))
        await hand.slowList.waitUntilHolding()
        for step in 0..<20 {
            let point = CGPoint(x: 200 + step * 10, y: 300)
            await hand.send(.leftMouseUp, point)
            await hand.send(.leftMouseDown, point)
        }
        await hand.send(.leftMouseUp, CGPoint(x: 400, y: 300))
        hand.slowList.release()
        try? await Task.sleep(for: .milliseconds(200))
        checks.expect(hand.looks.withLock { $0.all } == 1, "Clicks that ended while the window list was slow ask for nothing more")

        hand.slowList.arm()
        await hand.press(at: CGPoint(x: 100, y: 100))
        await hand.slowList.waitUntilHolding()
        await hand.send(.leftMouseUp, CGPoint(x: 100, y: 100))
        await hand.send(.leftMouseDown, CGPoint(x: 100, y: 100))
        await hand.send(.leftMouseDown, CGPoint(x: 120, y: 100))
        hand.slowList.release()
        await eventually { hand.looks.withLock { $0.all } >= 3 }
        try? await Task.sleep(for: .milliseconds(100))
        checks.expect(hand.looks.withLock { $0.all } == 3, "One look runs and only the newest press waits")
        await hand.send(.leftMouseUp, CGPoint(x: 120, y: 100))
        await hand.drag(to: middle(halves[1]))
        checks.expect(same(hand.frames, [halves[1], halves[0]]), "And the next drag works as ever")
        hand.close()
    }

    private static func eventsWithoutATime(_ checks: CheckList) async {
        for (happened, name) in [(0.0, "no time"), (ProcessInfo.processInfo.systemUptime + 600, "a time to come"),
                                 (ProcessInfo.processInfo.systemUptime - 30, "a time long past")] {
            let (_, f) = tiles()
            let hand = DragHand(f)
            await hand.press()
            await hand.send(.leftMouseDragged, CGPoint(x: 970, y: 980), happened: happened)
            for x in stride(from: 1000, through: 2800, by: 300) { await hand.carry(to: CGPoint(x: x, y: 700)) }
            await hand.letGo(at: CGPoint(x: 2800, y: 700))
            checks.expect(hand.previews == 0 && hand.results.isEmpty, "A press whose first movement gives \(name) is left alone")
            hand.close()
        }
        let (_, f) = tiles()
        let hand = DragHand(f)
        hand.stampsTicks = true
        await hand.drag(to: middle(halves[1]))
        checks.expect(same(hand.frames, [halves[1], halves[0]]), "Events stamped in ticks, as the hardware may, drag as well as any")
        hand.close()
    }

    private static func optionHeld(_ checks: CheckList) async {
        let usual = SystemTiling.current
        SystemTiling.current = { SystemTiling(option: true) }
        defer { SystemTiling.current = usual }
        let (_, f) = tiles()
        let hand = DragHand(f)
        await hand.pickUp()
        await hand.carry(to: middle(halves[1]))
        let lit = hand.shown != nil
        await hand.option(true)
        let held = hand.shown == nil
        await hand.option(false)
        checks.expect(lit && held && hand.shown != nil, "Pressing ⌥ clears the highlight with the pointer still, and letting go brings it back")
        await hand.letGo(at: middle(halves[1]))
        hand.close()
    }
}
