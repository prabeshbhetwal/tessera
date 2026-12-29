import CoreGraphics
import os
import TesseraCore

/// What the neighbour preview asks of an app that is slow to answer, and what it remembers of one that quit.
@MainActor
enum VerifySnapApps {
    private static let halves = VerifySnapFollowing.halves

    static func run(_ checks: CheckList) async {
        await dropsAReadThatAChangeOvertook(checks)
        await asksAnAppOneThingAtATime(checks)
        await learnsNothingFromAnAppThatQuit(checks)
    }

    private static func dropsAReadThatAChangeOvertook(_ checks: CheckList) async {
        let (f, gate, last) = VerifySnapFollowing.stalled(true)
        defer { f.watchers.stop() }
        gate.arm()
        let ring = SnapPreviewRing(f)
        await gate.waitUntilHolding()
        let before = last.withLock { $0 }
        VerifySnapFollowing.set(f, 1, to: ExecutorFixture.rect(1280, 1200))
        // Long enough to notice, and to start the read that replaces it.
        try? await Task.sleep(for: SnapPreviewFollower.interval * 5)
        gate.release()
        await eventually { ring.neighbours(f.display) != nil }
        try? await Task.sleep(for: .milliseconds(100))
        checks.expect(ring.neighbours(f.display) != nil && last.withLock { $0 } == before + 1,
                      "A read that a change overtook asks no more apps")
        await ring.close()
    }

    private static func asksAnAppOneThingAtATime(_ checks: CheckList) async {
        let windows = VerifySnapPreview.fixture(halves), gate = Gate(), asked = OSAllocatedUnfairLock(initialState: 0)
        let f = ExecutorFixture(windows, read: { window in
            if window == windows.windows[1] {
                asked.withLock { $0 += 1 }
                gate.pass()
            }
            return windows.read(window)
        })
        defer { f.watchers.stop() }
        f.watchers.watch(windows.visible(), display: f.display)
        gate.arm()
        let first = SnapPreviewRing(f)
        await gate.waitUntilHolding()
        let held = asked.withLock { $0 }
        await first.close()
        for _ in 0..<3 {
            let ring = SnapPreviewRing(f)
            try? await Task.sleep(for: SnapPreviewFollower.interval)
            await ring.close()
        }
        checks.expect(gate.holding && asked.withLock { $0 } == held, "Opening the Ring again doesn't ask an app that still owes an answer")
        gate.release()
        await eventually { !gate.holding }
        try? await Task.sleep(for: .milliseconds(100))
        checks.expect(asked.withLock { $0 } == held, "Closed Rings leave no questions behind")
    }

    private static func learnsNothingFromAnAppThatQuit(_ checks: CheckList) async {
        for quits in [false, true] {
            let windows = VerifySnapPreview.fixture(halves, minimumWidths: [1: 1800]), gate = Gate()
            let f = ExecutorFixture(windows, write: { frame, window, crossing in
                if window == windows.windows[1] { gate.pass() }
                return windows.write(frame, window, crossing)
            })
            defer { f.watchers.stop() }
            gate.arm()
            let move = Task { await f.service.apply(ExecutorFixture.rect(2560, 1280), to: windows.windows[1], primaryHeight: 1000, crossingDisplays: false) }
            await gate.waitUntilHolding()
            if quits { await f.service.forgetSizes(pid: windows.windows[1].pid) }
            gate.release()
            _ = await move.value
            let refuses = await !f.service.sizes.limits(of: windows.windows[1]).allow(CGSize(width: 1280, height: 1000))
            checks.expect(refuses != quits, quits ? "A move that ends after its app quit teaches nothing" : "A refused move teaches the size")
        }
    }
}
