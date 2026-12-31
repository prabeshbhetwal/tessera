import AppKit
import os
import TesseraCore

/// What dragging costs, and that nothing moves under a held button.
extension VerifyWindowDrags {
    static func waitsForTheHand(_ checks: CheckList) async {
        let held = OSAllocatedUnfairLock(initialState: false), early = OSAllocatedUnfairLock(initialState: 0)
        let windows = ClosePriorityFixture(Array(zip(apps, split)), frontToBack: [0, 1])
        let f = Fixture(windows, write: { goal, window, crossing in
            if held.withLock({ $0 }) { early.withLock { $0 += 1 } }
            return windows.write(goal, window, crossing)
        })
        f.watchers.watch(windows.visible(), display: f.display)
        var sawHeldDrop = false
        f.watchers.mouseDown = { [weak executor = f.executor] in
            let down = held.withLock { $0 }
            if down, executor?.windowDrop != nil { sawHeldDrop = true }
            return down
        }
        let hand = DragHand(f)
        defer { hand.close() }
        await hand.pickUp()
        await hand.carry(to: middle(split[1]))
        await eventually { hand.shown?.frame == split[1] }
        held.withLock { $0 = true }
        // The monitor delivers the drop asynchronously. Start the hold once the command
        // has seen the other button, even if the mouse-up was slow to arrive.
        let release = Task { await hand.letGo(at: middle(split[1])) }
        await eventually { sawHeldDrop || !hand.results.isEmpty }
        try? await Task.sleep(for: .milliseconds(400))
        held.withLock { $0 = false }
        await release.value
        checks.expect(sawHeldDrop, "The swap saw the second button held after the drop")
        checks.expect(early.withLock { $0 } == 0, "Nothing is written until every button is up")
        await eventually { !hand.results.isEmpty }
        checks.expect(hand.results.first?.ok == true && same(hand.frames, [split[1], split[0]]),
                      "The swap completes once every button is up", seen: ["Frames \(hand.frames), results \(hand.results)"])
    }

    static func costsNothing(_ checks: CheckList) async {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let windows = ClosePriorityFixture(Array(zip(apps, split)), frontToBack: [0, 1])
        let f = Fixture(windows, read: { window in
            reads.withLock { $0 += 1 }
            return windows.read(window)
        })
        f.watchers.watch(windows.visible(), display: f.display)
        try? await Task.sleep(for: .milliseconds(500))
        f.model.settings.dragSwapsWindows = false
        let hand = DragHand(f)
        defer { hand.close() }
        let idle = reads.withLock { $0 }
        checks.expect(!hand.controller.isListening, "With both features off, nothing listens")
        await hand.drag(to: middle(split[1]))
        checks.expect(hand.looks.withLock { $0.all } == 0 && hand.previews == 0 && hand.results.isEmpty && f.frame(1) == split[1], "And a drag does nothing")
        hand.place(split[0], of: 0)

        f.model.settings.dragSwapsWindows = true
        hand.controller.update(isReady: true)
        checks.expect(hand.controller.isListening, "Turning one on starts listening")
        await hand.pickUp()
        let began = (apps: reads.withLock { $0 }, looks: hand.looks.withLock { $0.all })
        for step in 0..<150 { await hand.send(.leftMouseDragged, CGPoint(x: 400 + step, y: 500)) }
        let ended = (apps: reads.withLock { $0 }, looks: hand.looks.withLock { $0.all })
        checks.expect(ended == began && idle <= began.apps, "Moving asks no app and no window server anything")
        checks.expect(hand.looks.withLock { $0.onMain } == 0, "Windows are looked up off the main thread")
        await hand.letGo(at: CGPoint(x: 549, y: 500))
        f.model.settings.dragSwapsWindows = false
        hand.controller.update(isReady: true)
        checks.expect(!hand.controller.isListening, "Turning the last one off stops it")
    }
}
