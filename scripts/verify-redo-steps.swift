import AppKit
import os
import TesseraCore

/// Which step Redo comes to, and which moves an Undo in the queue means.
@MainActor
extension VerifyRedo {
    static func steps(_ checks: CheckList) async {
        await aStepBehindAClosedWindow(checks)
        await aQueuedUndoMeansOlderMoves(checks)
    }

    /// One window moved, then the two beside each other snapped, and both undone. The first window has closed since, so
    /// Redo comes to the snap next.
    private static func behindAClosedWindow() async -> Fixture {
        let closed = OSAllocatedUnfairLock(initialState: false), third = CGWindowID(380_002)
        let windows = ClosePriorityFixture([("fixture.a", halves[0]), ("fixture.b", halves[1]), ("fixture.c", Fixture.rect(100, 700))],
                                           frontToBack: [0, 1])
        let f = Fixture(windows, read: { window in
            window.windowID == third && closed.withLock { $0 } ? nil : windows.read(window)
        }, write: { frame, window, crossing in
            window.windowID == third && closed.withLock { $0 } ? false : windows.write(frame, window, crossing)
        })
        f.watchers.watch(windows.visible(), display: f.display)
        _ = await f.service.apply(Fixture.rect(900, 700), to: windows.windows[2], primaryHeight: 1000, crossingDisplays: false)
        _ = await f.snap(0, to: Fixture.rect(0, 1280))
        _ = await f.undo()
        _ = await f.undo()
        closed.withLock { $0 = true }
        return f
    }

    private static func aStepBehindAClosedWindow(_ checks: CheckList) async {
        let untouched = await behindAClosedWindow()
        defer { untouched.watchers.stop() }
        let could = await untouched.executor.canRedo(), redone = await redo(untouched)
        checks.expect(could && redone.ok && untouched.frame(0) == Fixture.rect(0, 1280) && untouched.frame(1) == Fixture.rect(1280, 2560),
                      "Redo passes over a step whose window has closed")

        // Closed before Redo looks, or just after.
        for isLate in [false, true] {
            let f = await behindAClosedWindow()
            defer { f.watchers.stop() }
            VerifySnapFollowing.set(f, 0, to: halves[1])
            let says = isLate ? nil : await redo(f).message, late = isLate ? await f.service.redoLast(excluding: []) : nil
            let isNothing = if case .nothing = late?.outcome { true } else { says == "Nothing to redo" }
            checks.expect(isNothing && f.frame(0) == halves[1] && f.frame(1) == halves[1],
                          "And leaves the step behind it alone if one of its windows was moved by hand\(isLate ? ", however late the other closed" : "")")
        }

        let closed = OSAllocatedUnfairLock(initialState: false)
        let alone = pair(read: { windows in { window in closed.withLock { $0 } ? nil : windows.read(window) } })
        defer { alone.watchers.stop() }
        _ = await alone.service.apply(Fixture.rect(0, 1280), to: alone.windows.windows[0], primaryHeight: 1000, crossingDisplays: false)
        _ = await alone.undo()
        let before = await alone.executor.canRedo()
        closed.withLock { $0 = true }
        let after = await alone.executor.canRedo()
        checks.expect(before && !after, "Redo is grey once every window it would move has closed")
    }

    /// The second Undo waits for the first. A move made straight after it was pressed is not one it means.
    private static func aQueuedUndoMeansOlderMoves(_ checks: CheckList) async {
        let gate = Gate()
        let f = pair(write: { windows in { frame, window, crossing in
            if window == windows.windows[0] { gate.pass() }
            return windows.write(frame, window, crossing)
        } })
        defer { f.watchers.stop() }
        func move(_ index: Int, to goal: CGRect) async {
            _ = await f.service.apply(goal, to: f.windows.windows[index], primaryHeight: 1000, crossingDisplays: false)
        }
        await move(0, to: Fixture.rect(0, 1280))
        await move(0, to: Fixture.rect(0, 960))
        gate.arm()
        let first = Task { await f.undo() }
        await gate.waitUntilHolding()
        let second = Task { await f.undo() }
        let newer = Task { await move(1, to: Fixture.rect(2400, 700)) }
        await newer.value
        gate.release()
        _ = await (first.value, second.value)
        checks.expect(f.frame(0) == halves[0] && f.frame(1) == Fixture.rect(2400, 700),
                      "An Undo in the queue leaves a move made after it was pressed alone")
    }
}
