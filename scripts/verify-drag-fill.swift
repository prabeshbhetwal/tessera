import AppKit
import os
import TesseraCore

/// A window dropped while a closed window's space is being filled around it.
@MainActor
extension VerifyWindowDrags {
    private static let edge = CGPoint(x: 3839, y: 500)

    static func dropsDuringAFill(_ checks: CheckList) async {
        await dropBeforeAFillsFirstWrite(checks)
        await callOffPartway(checks)
    }

    /// Closes the window at `closed`, so the ones left fill its space.
    private static func filling(_ frames: [CGRect], closed: Int, snapSeconds: Double = 0, split: LearnedSplit? = nil,
                                onWrite: @escaping @Sendable (CGRect, WindowRef) -> Void = { _, _ in }) -> ExecutorFixture {
        let names = ["fixture.browser", "fixture.editor", "fixture.chat", "fixture.notes"]
        let windows = ClosePriorityFixture(Array(zip(names, frames)), frontToBack: Array(frames.indices))
        let f = Fixture(windows, write: { frame, window, crossing in
            defer { onWrite(frame, window) }
            return windows.write(frame, window, crossing)
        })
        f.model.settings.dragSnap.enabled = true
        f.model.settings.splitRebalancesOnSnap = false
        f.model.settings.snapSeconds = snapSeconds
        f.model.settings.learnedSplits = split.map { [$0] } ?? []
        f.watchers.watch(windows.visible(), display: f.display)
        windows.remove(closed)
        f.watchers.watchers[f.key]?.handle(kAXUIElementDestroyedNotification, element: windows.windows[closed].element)
        return f
    }

    /// The button goes down between the fill's last look at it and its first write, which then waits for the drop.
    private static func dropBeforeAFillsFirstWrite(_ checks: CheckList) async {
        let thirds = [Fixture.rect(0, 1280), Fixture.rect(1280, 1280), Fixture.rect(2560, 1280)]
        let key = Fixture(ClosePriorityFixture(Array(zip(apps, thirds)), frontToBack: [0, 1, 2])).key
        let split = VerifyClosePriority.split([apps[0], apps[2]], widths: [1920, 1920], updated: 1, display: key)
        let f = filling(thirds, closed: 1, split: split), watchers = f.watchers, up = OSAllocatedUnfairLock(initialState: false)
        watchers.mouseDown = { !up.withLock { $0 } && !watchers.movingFills.isEmpty }
        await eventually { !watchers.movingFills.isEmpty }
        let hand = DragHand(f), waited = f.frame(0) == thirds[0]
        await hand.pickUp()
        await hand.carry(to: edge)
        // The fill goes on once the button is up, so it stays down here until the drop has been taken.
        let letting = Task { await hand.letGo(at: edge) }
        await eventually { f.executor.windowDrop != nil }
        up.withLock { $0 = true }
        await letting.value
        checks.expect(waited && hand.results.map(\.ok) == [true] && f.frame(0) == halves[1],
                      "A window dropped on an edge as a fill is about to resize it still snaps")
        try? await Task.sleep(for: .seconds(1))
        checks.expect(f.frame(0) == halves[1] && watchers.stoppedFills.isEmpty, "The fill that drop stopped never comes back")
        hand.close()
    }

    /// The fill is gliding two windows while the person drags a third, and Esc comes before the drop has begun.
    private static func callOffPartway(_ checks: CheckList) async {
        let quarters = (0..<4).map { Fixture.rect(CGFloat($0) * 960, 960) }
        let whole = filling(quarters, closed: 1)
        await eventually { whole.frame(0) != quarters[0] && whole.watchers.workspaceStore[whole.origin]?.recoveryPending == false }
        let filled = [0, 2, 3].map(whole.frame)
        whole.watchers.stop()

        // A glide lasts a second at most, and a busy Mac can take longer than that to get to the drop. So the first window's
        // app holds the fill partway until the drop has been taken.
        let partway = Gate(), held = OSAllocatedUnfairLock(initialState: false)
        partway.arm()
        let f = filling(quarters, closed: 1, snapSeconds: 1) { frame, window in
            if window.windowID == 380_000, frame.width > 970, frame.width < 1900 { partway.pass() }
        }
        await partway.waitUntilHolding()
        let hand = DragHand(f, dragging: 3)
        await hand.pickUp()
        await hand.carry(to: edge)
        f.watchers.mouseDown = { held.withLock { $0 } }
        held.withLock { $0 = true }
        let letting = Task { await hand.letGo(at: edge) }
        await eventually { f.executor.windowDrop != nil }
        partway.release()
        await eventually { f.watchers.movingFills.isEmpty }
        let stopped = [0, 2].map(f.frame)
        try? await Task.sleep(for: .milliseconds(300))
        let isStill = [0, 2].map(f.frame) == stopped && stopped != [filled[0], filled[1]] && stopped != [quarters[0], quarters[2]]
        checks.expect(f.executor.windowDrop != nil && isStill, "A fill gliding as a window is dropped stops where it is")
        hand.controller.escape()
        held.withLock { $0 = false }
        await letting.value
        // As near as Tessera itself asks: a busy Mac can stop the glide just short of its end.
        let isFilled = { zip([0, 2, 3].map(f.frame), filled).allSatisfy { WindowService.matches($0, $1) } }
        await eventually { isFilled() && f.watchers.pendingFills[f.key] == nil }
        checks.expect(isFilled(), "Once that drop is called off, the fill carries on to the same places")
        let undone = await f.undo()
        checks.expect(undone && f.frame(0) == quarters[0] && f.frame(2) == quarters[2], "One Undo takes back a fill that stopped and carried on")
        hand.close()
    }
}
