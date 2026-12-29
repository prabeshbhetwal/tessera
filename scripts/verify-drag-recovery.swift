import AppKit
import os
import TesseraCore

/// A drop that is called off gives back the gap recovery it was holding up.
@MainActor
extension VerifyWindowDrags {
    static func calledOffRecovery(_ checks: CheckList) async {
        await calledOffAfterItsClaim(checks)
        await calledOffAsANeighbourMoves(checks)
        await calledOffAtItsFirstWrite(checks)
        await calledOffBeforeItsClaim(checks)
    }

    private static func tiles(balancing: Bool = true) -> ExecutorFixture {
        let windows = ClosePriorityFixture(Array(zip(apps, halves)), frontToBack: [0, 1])
        let f = Fixture(windows)
        f.model.settings.dragSnap.enabled = true
        f.model.settings.splitRebalancesOnSnap = balancing
        f.watchers.watch(windows.visible(), display: f.display)
        return f
    }

    private static func recovers(_ f: ExecutorFixture) -> Bool {
        f.watchers.workspaceStore[f.origin]?.recoveryPending == true
            && (f.watchers.pendingResumes[f.key] != nil || f.watchers.pendingFills[f.key] != nil)
    }

    /// Another button goes down as the drop claims the display, so its first write waits, and Esc comes then.
    private static func calledOffAfterItsClaim(_ checks: CheckList) async {
        let edge = CGPoint(x: 3839, y: 500)
        for (name, point, newer) in [("A balanced edge snap", edge, false), ("A swap", middle(halves[1]), false),
                                     ("An edge snap a newer command follows", edge, true)] {
            let f = tiles(), up = OSAllocatedUnfairLock(initialState: false)
            let hand = DragHand(f)
            await hand.pickUp()
            await hand.carry(to: point)
            let dropped = f.frame(0), watchers = f.watchers, origin = f.origin
            watchers.workspaceStore[origin]?.recoveryPending = true
            watchers.mouseDown = { !up.withLock { $0 } && watchers.workspaceStore[origin]?.recoveryPending == false }
            let letting = Task { await hand.letGo(at: point) }
            await eventually { watchers.workspaceStore[origin]?.recoveryPending == false }
            let claimed = watchers.workspaceStore[origin]?.recoveryPending == false
            hand.controller.escape()
            if newer {
                let context = f.service.mutationContext
                _ = context.overridingLayouts(context.capture(), on: [f.key])
            }
            up.withLock { $0 = true }
            await letting.value
            let unmoved = f.frame(0) == dropped && f.frame(1) == halves[1]
            if newer {
                checks.expect(claimed && unmoved && !recovers(f), "\(name), called off, leaves the display to that command")
            } else {
                checks.expect(claimed && unmoved && recovers(f), "\(name) called off after claiming the display gives its gap recovery back")
            }
            hand.close()
        }
    }

    /// The neighbour turns out to have moved once the display is claimed, which would leave the window to snap alone, and
    /// Esc comes in the same moment.
    private static func calledOffAsANeighbourMoves(_ checks: CheckList) async {
        let windows = ClosePriorityFixture(Array(zip(apps, halves)), frontToBack: [0, 1]), neighbour = windows.windows[1]
        let onRead = OSAllocatedUnfairLock<(@Sendable () -> Bool)?>(initialState: nil), moved = OSAllocatedUnfairLock(initialState: false)
        let f = Fixture(windows, read: { window in
            guard window == neighbour, onRead.withLock({ $0 })?() == true else { return windows.read(window) }
            moved.withLock { $0 = true }
            return windows.read(window)?.offsetBy(dx: 60, dy: 0)
        })
        f.model.settings.dragSnap.enabled = true
        f.watchers.watch(windows.visible(), display: f.display)
        let hand = DragHand(f), edge = CGPoint(x: 3839, y: 500), context = f.service.mutationContext, key = f.key
        await hand.pickUp()
        await hand.carry(to: edge)
        let dropped = f.frame(0), before = context.capture(), cancellation = hand.controller.cancellation
        f.watchers.workspaceStore[f.origin]?.recoveryPending = true
        onRead.withLock { $0 = {
            guard !context.isCurrent(before, on: [key]) else { return false }
            cancellation.bump()
            return true
        } }
        await hand.letGo(at: edge)
        checks.expect(moved.withLock { $0 } && f.frame(0) == dropped && recovers(f),
                      "An edge snap called off as its neighbour moves gives its gap recovery back")
        hand.close()
    }

    /// A window moved on its own asks about the button only as its first write comes up, long after the claim.
    private static func calledOffAtItsFirstWrite(_ checks: CheckList) async {
        let usual = HandPause.anyButtonDown, f = tiles(balancing: false), edge = CGPoint(x: 3839, y: 500)
        defer { HandPause.anyButtonDown = usual }
        let hand = DragHand(f), asked = OSAllocatedUnfairLock(initialState: false), cancellation = hand.controller.cancellation
        await hand.pickUp()
        await hand.carry(to: edge)
        let dropped = f.frame(0)
        f.watchers.workspaceStore[f.origin]?.recoveryPending = true
        HandPause.anyButtonDown = {
            asked.withLock { $0 = true }
            cancellation.bump()
            return false
        }
        await hand.letGo(at: edge)
        checks.expect(asked.withLock { $0 } && f.frame(0) == dropped && recovers(f),
                      "A plain edge snap called off as its first write comes up gives its gap recovery back")
        hand.close()
    }

    /// The button that came up isn't the only one held, so the drop waits, and Esc comes before it has claimed anything.
    private static func calledOffBeforeItsClaim(_ checks: CheckList) async {
        let f = tiles(), held = OSAllocatedUnfairLock(initialState: true), edge = CGPoint(x: 3839, y: 500)
        f.watchers.mouseDown = { held.withLock { $0 } }
        let hand = DragHand(f)
        await hand.pickUp()
        await hand.carry(to: edge)
        f.watchers.workspaceStore[f.origin]?.recoveryPending = true
        f.watchers.resumeWorkspace(f.origin)
        let letting = Task { await hand.letGo(at: edge) }
        await eventually { f.executor.windowDrop != nil }
        let holding = f.executor.windowDrop != nil
        try? await Task.sleep(for: .milliseconds(100))
        hand.controller.escape()
        held.withLock { $0 = false }
        await letting.value
        checks.expect(holding && recovers(f), "A drop called off before it claims the display leaves a waiting gap recovery waiting")
        hand.close()
    }
}
