import AppKit
import os
import TesseraCore

/// The neighbour preview while the Ring stays open: it keeps up with windows that change, and never holds up a move.
@MainActor
enum VerifySnapFollowing {
    static func run(_ checks: CheckList) async {
        await followsWindowsThatChange(checks)
        await asksNoAppUntilSomethingChanges(checks)
        await neverHoldsUpAMove(checks)
        await dropsReadsWhenTheRingCloses(checks)
    }

    /// An open Ring: the surroundings it last got, as `Coordinator` keeps them. The pointer never moves.
    @MainActor private final class Ring {
        var context: SnapPreviewContext?
        private(set) var cleared = 0
        private(set) var task: Task<Void, Never>?

        init(_ f: ExecutorFixture) {
            task = Task { [current = f.frame(0), ticket = f.service.mutationContext.capture()] in
                await f.executor.followSnapSurroundings(of: f.windows.windows[0], current: current, displays: f.displays.displays,
                                                        ticket: ticket) { [weak self] context in
                    if context == nil { self?.cleared += 1 }
                    self?.context = context
                }
            }
        }

        func close() async { task?.cancel(); await task?.value }
    }

    private static let halves = [ExecutorFixture.rect(0, 1920), ExecutorFixture.rect(1920, 1920)]

    private static func set(_ f: ExecutorFixture, _ index: Int, to frame: CGRect) {
        let id = f.windows.windows[index].windowID!
        f.windows.state.withLock { $0.frames[id] = CoordinateSpace.toAX(frame, primaryHeight: f.windows.usable.height) }
    }

    private static func followsWindowsThatChange(_ checks: CheckList) async {
        let goal = halves[1]
        func check(_ name: String, _ frames: [CGRect], hidden: Int? = nil, tiled: Bool = false, change: (ExecutorFixture) -> Void) async {
            let windows = VerifySnapPreview.fixture(frames)
            // A window that isn't open yet is off the list, as the window server keeps it.
            if let hidden { windows.state.withLock { $0.frontToBack.removeAll { $0 == windows.windows[hidden] } } }
            let f = ExecutorFixture(windows)
            defer { f.watchers.stop() }
            if tiled { f.watchers.watch(windows.visible(), display: f.display) }
            let ring = Ring(f)
            await eventually { !VerifySnapPreview.preview(f, ring.context, goal).isEmpty }
            let first = VerifySnapPreview.preview(f, ring.context, goal)
            let clock = ContinuousClock(), changed = clock.now
            change(f)
            await eventually { ring.cleared > 0 }
            let took = clock.now - changed
            checks.expect(!first.isEmpty && ring.cleared > 0, "The outline clears with the pointer still when \(name)")
            print("INFO: cleared after \(took)")
            await eventually { ring.context != nil }
            let shown = VerifySnapPreview.preview(f, ring.context, goal)
            await ring.close()
            let written = await VerifySnapPreview.snap(f, to: goal)
            checks.expect(ring.context != nil && VerifySnapPreview.same(shown, written),
                          "What is shown next is what the snap does when \(name)")
            if !VerifySnapPreview.same(shown, written) { print("  shown \(shown)\n  written \(written)") }
        }
        await check("the other window closes", halves) { $0.windows.remove(1) }
        await check("another window opens", halves + [CGRect(x: 1000, y: 100, width: 1800, height: 800)], hidden: 2) { f in
            f.windows.state.withLock { $0.frontToBack.insert(f.windows.windows[2], at: 0) }
        }
        await check("a window moves", halves) { set($0, 1, to: ExecutorFixture.rect(2400, 1440)) }
        await check("a tiled window moves", halves, tiled: true) { set($0, 1, to: ExecutorFixture.rect(2400, 1440)) }

        // The snap goes by where its own window was when the Ring opened.
        let f = ExecutorFixture(VerifySnapPreview.fixture(halves))
        defer { f.watchers.stop() }
        let ring = Ring(f)
        await eventually { ring.context != nil }
        set(f, 0, to: ExecutorFixture.rect(200, 1500))
        await eventually { ring.cleared > 0 }
        try? await Task.sleep(for: CommandExecutor.surroundingsInterval * 4)
        checks.expect(ring.cleared == 1 && ring.context == nil, "Nothing is shown once the window about to move has moved by itself")
        await ring.close()
    }

    private static func asksNoAppUntilSomethingChanges(_ checks: CheckList) async {
        let windows = VerifySnapPreview.fixture(halves)
        let count = OSAllocatedUnfairLock(initialState: (apps: 0, looks: 0, onMain: 0))
        let f = ExecutorFixture(windows, read: { window in
            count.withLock { $0.apps += 1 }
            return windows.read(window)
        }, rows: {
            count.withLock { $0.looks += 1; if Thread.isMainThread { $0.onMain += 1 } }
            return windows.windowServerRows()
        })
        defer { f.watchers.stop() }
        f.watchers.watch(windows.visible(), display: f.display)
        let ring = Ring(f)
        await eventually { ring.context != nil }
        let opened = count.withLock { $0 }
        await eventually { count.withLock { $0.looks } >= opened.looks + 4 }
        let later = count.withLock { $0 }
        checks.expect(later.looks > opened.looks && later.apps == opened.apps && ring.cleared == 0,
                      "While nothing changes, no app is asked and the outline stays")
        checks.expect(later.onMain == 0, "Windows are looked for off the main thread")
        await ring.close()
        let closed = count.withLock { $0.looks }
        try? await Task.sleep(for: CommandExecutor.surroundingsInterval * 3)
        checks.expect(count.withLock { $0.looks } == closed, "Looking stops when the Ring closes")

        // The real window server, for what a look costs.
        let live = WindowService(), clock = ContinuousClock()
        var times: [Duration] = []
        for _ in 0..<50 { times.append(await clock.measure { _ = await live.windowsInSight() }) }
        times.sort()
        print("INFO: one look at the windows on this Mac: median \(times[25]), slowest \(times[49]), every \(CommandExecutor.surroundingsInterval)")
    }

    /// A tiled group whose second window's app doesn't answer the preview.
    private static func stalled(_ thirds: Bool = false) -> (ExecutorFixture, Gate, OSAllocatedUnfairLock<Int>) {
        let frames = thirds ? (0..<3).map { ExecutorFixture.rect(CGFloat($0) * 1280, 1280) } : halves
        let windows = VerifySnapPreview.fixture(frames), gate = Gate(), last = OSAllocatedUnfairLock(initialState: 0)
        let f = ExecutorFixture(windows, read: { window in
            if window == windows.windows[1] { gate.pass() }
            if window == windows.windows.last { last.withLock { $0 += 1 } }
            return windows.read(window)
        })
        f.watchers.watch(windows.visible(), display: f.display)
        return (f, gate, last)
    }

    private static func neverHoldsUpAMove(_ checks: CheckList) async {
        let (f, gate, _) = stalled()
        defer { f.watchers.stop() }
        gate.arm()
        let ring = Ring(f)
        await gate.waitUntilHolding()
        let written = await VerifySnapPreview.snap(f, to: ExecutorFixture.rect(0, 2560))
        checks.expect(gate.holding && written == [ExecutorFixture.rect(2560, 1280)],
                      "A snap moves a window while the preview's read of it is still waiting")
        gate.release()
        await ring.close()
    }

    private static func dropsReadsWhenTheRingCloses(_ checks: CheckList) async {
        let (f, gate, last) = stalled(true)
        defer { f.watchers.stop() }
        gate.arm()
        let ring = Ring(f)
        await gate.waitUntilHolding()
        let before = last.withLock { $0 }
        await ring.close()
        checks.expect(gate.holding && ring.context == nil, "Closing the Ring doesn't wait for a read still with an app")
        gate.release()
        await eventually { !gate.holding }
        try? await Task.sleep(for: .milliseconds(100))
        checks.expect(last.withLock { $0 } == before, "Reads that hadn't started are dropped")
    }
}
