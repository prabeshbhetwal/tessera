import AppKit
import os
import TesseraCore

/// An open Ring whose pointer never moves: what its follower last said, as `Coordinator` keeps it.
@MainActor
final class SnapPreviewRing {
    private(set) var context: SnapPreviewContext?
    private(set) var all: [SnapPreviewContext] = []
    private(set) var finished = false
    private var task: Task<Void, Never>?

    init(_ f: ExecutorFixture, windowOutline: Bool = true) {
        var preview = PreviewSettings()
        preview.showCurrentOutline = windowOutline
        let follower = SnapPreviewFollower(f.executor, window: f.windows.windows[0], current: f.frame(0), displays: f.displays.displays,
                                           ticket: f.service.mutationContext.capture(), preview: preview) { [weak self] context in
            self?.context = context
            self?.all.append(context)
        }
        task = Task { [weak self] in
            await follower.run()
            self?.finished = true
        }
    }

    func neighbours(_ display: DisplayContext) -> SnapSurroundings.Group? { context?.surroundings.groups[display.id.storageKey] }
    func close() async { task?.cancel(); await task?.value }
}

/// The neighbour preview while the Ring stays open: it keeps up with windows that change, and never holds up a move.
@MainActor
enum VerifySnapFollowing {
    static func run(_ checks: CheckList) async {
        await followsWindowsThatChange(checks)
        await asksNoAppUntilSomethingChanges(checks)
        await neverHoldsUpAMove(checks)
        await dropsReadsWhenTheRingCloses(checks)
        await noticesChangesDuringASlowRead(checks)
        await neverShowsFramesFromBeforeAChange(checks)
        await followsTheWindowAboutToMove(checks)
        await leavesABusyDisplayOut(checks)
        await triesAgainAfterAFailedRead(checks)
    }

    /// Far more than the 0.2 s it takes, for a busy CI machine, and far less than a held read lasts.
    private static let soon = Duration.seconds(5)

    /// Waits for `condition`, and says whether it came true in time.
    private static func soon(_ condition: @MainActor () -> Bool) async -> Bool {
        let clock = ContinuousClock(), began = clock.now
        await eventually(condition)
        return condition() && clock.now - began < soon
    }

    static let halves = [ExecutorFixture.rect(0, 1920), ExecutorFixture.rect(1920, 1920)]

    static func set(_ f: ExecutorFixture, _ index: Int, to frame: CGRect) {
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
            let ring = SnapPreviewRing(f)
            await eventually { !VerifySnapPreview.preview(f, ring.context, goal).isEmpty }
            let shownFirst = !VerifySnapPreview.preview(f, ring.context, goal).isEmpty
            let clock = ContinuousClock(), changed = clock.now
            change(f)
            let cleared = await soon { ring.neighbours(f.display) == nil }
            print("INFO: cleared after \(clock.now - changed)")
            checks.expect(shownFirst && cleared, "The outline clears with the pointer still when \(name)")
            await eventually { ring.neighbours(f.display) != nil }
            let shown = VerifySnapPreview.preview(f, ring.context, goal), again = ring.neighbours(f.display) != nil
            await ring.close()
            let written = await VerifySnapPreview.snap(f, to: goal)
            checks.expect(again && VerifySnapPreview.same(shown, written),
                          "What is shown next is what the snap does when \(name)")
            if !VerifySnapPreview.same(shown, written) { print("  shown \(shown)\n  written \(written)") }
        }
        await check("the other window closes", halves) { $0.windows.remove(1) }
        await check("another window opens", halves + [CGRect(x: 1000, y: 100, width: 1800, height: 800)], hidden: 2) { f in
            f.windows.state.withLock { $0.frontToBack.insert(f.windows.windows[2], at: 0) }
        }
        await check("a window moves", halves) { set($0, 1, to: ExecutorFixture.rect(2400, 1440)) }
        await check("a tiled window moves", halves, tiled: true) { set($0, 1, to: ExecutorFixture.rect(2400, 1440)) }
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
        let ring = SnapPreviewRing(f)
        await eventually { ring.context != nil }
        let opened = count.withLock { $0 }
        await eventually { count.withLock { $0.looks } >= opened.looks + 4 }
        let later = count.withLock { $0 }
        checks.expect(later.looks > opened.looks && later.apps == opened.apps && ring.all.count == 1,
                      "While nothing changes, no app is asked and the outline stays")
        checks.expect(later.onMain == 0, "Windows are looked for off the main thread")
        await ring.close()
        let closed = count.withLock { $0.looks }
        try? await Task.sleep(for: SnapPreviewFollower.interval * 3)
        checks.expect(count.withLock { $0.looks } == closed, "Looking stops when the Ring closes")

        // The real window server, for what a look costs.
        let live = WindowService(), clock = ContinuousClock()
        var times: [Duration] = []
        for _ in 0..<50 { times.append(await clock.measure { _ = await live.windowsInSight(including: windows.windows[0], primaryHeight: 0) }) }
        times.sort()
        print("INFO: one look at the windows on this Mac: median \(times[25]), slowest \(times[49]), every \(SnapPreviewFollower.interval)")
    }

    /// A tiled group whose second window's app doesn't answer the preview.
    static func stalled(_ thirds: Bool = false) -> (ExecutorFixture, Gate, OSAllocatedUnfairLock<Int>) {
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
        let ring = SnapPreviewRing(f)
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
        let ring = SnapPreviewRing(f)
        await gate.waitUntilHolding()
        let before = last.withLock { $0 }
        await ring.close()
        checks.expect(gate.holding && ring.context == nil, "Closing the Ring doesn't wait for a read still with an app")
        gate.release()
        await eventually { !gate.holding }
        try? await Task.sleep(for: .milliseconds(100))
        checks.expect(last.withLock { $0 } == before, "Reads that hadn't started are dropped")
    }

    /// Two tiled windows on the first display and a loose one on the second, whose app holds its first read.
    private static func slowSecondDisplay(rows: ((ClosePriorityFixture) -> @Sendable () -> [[String: Any]])? = nil,
                                          holds: Bool = true) -> (ExecutorFixture, Gate) {
        let windows = VerifySnapPreview.fixture(halves + [ExecutorFixture.rect(3840, 3840)]), gate = Gate()
        let f = ExecutorFixture(windows, secondDisplay: true, visible: { display, _, _, retaining in
            if display.minX > 0 { gate.pass() }
            return windows.visible(on: display, retaining: retaining)
        }, rows: rows?(windows))
        f.watchers.watch(windows.visible(on: f.display.frame, retaining: []), display: f.display)
        if holds { gate.arm() }
        return (f, gate)
    }

    private static func noticesChangesDuringASlowRead(_ checks: CheckList) async {
        let (f, gate) = slowSecondDisplay()
        defer { f.watchers.stop() }
        let ring = SnapPreviewRing(f)
        await gate.waitUntilHolding()
        let drawn = await soon { !VerifySnapPreview.preview(f, ring.context, halves[1]).isEmpty }
        let moved = ExecutorFixture.rect(2400, 1440)
        set(f, 1, to: moved)
        let cleared = await soon { ring.neighbours(f.display) == nil }
        let shown = await soon { ring.neighbours(f.display)?.neighbours.map(\.frame) == [moved] }
        checks.expect(drawn && cleared && shown && gate.holding,
                      "A window that moves is noticed and read again while another display's app still doesn't answer")
        gate.release()
        await ring.close()
    }

    private static func neverShowsFramesFromBeforeAChange(_ checks: CheckList) async {
        let windows = VerifySnapPreview.fixture(halves), gate = Gate()
        let f = ExecutorFixture(windows, read: { window in
            let frame = windows.read(window)
            if window == windows.windows[1] { gate.pass() }
            return frame
        })
        defer { f.watchers.stop() }
        f.watchers.watch(windows.visible(), display: f.display)
        gate.arm()
        let ring = SnapPreviewRing(f)
        await gate.waitUntilHolding()
        // The app has answered, and the answer is out of date before it arrives.
        let moved = ExecutorFixture.rect(2400, 1440)
        set(f, 1, to: moved)
        gate.release()
        await eventually { ring.neighbours(f.display) != nil }
        let shown = ring.all.compactMap { $0.surroundings.groups[f.key]?.neighbours.map(\.frame) }
        checks.expect(!shown.isEmpty && shown.allSatisfy { $0 == [moved] }, "Frames read before a change are never shown")
        await ring.close()
    }

    /// With rebalancing off no neighbour moves, and the window's own outline still has to be right.
    private static func followsTheWindowAboutToMove(_ checks: CheckList) async {
        for rebalancing in [true, false] {
            let f = ExecutorFixture(VerifySnapPreview.fixture(halves))
            defer { f.watchers.stop() }
            f.model.settings.splitRebalancesOnSnap = rebalancing
            let ring = SnapPreviewRing(f), name = "with rebalancing \(rebalancing ? "on" : "off")"
            if rebalancing { await eventually { ring.neighbours(f.display) != nil } }
            set(f, 0, to: ExecutorFixture.rect(200, 1500))
            let gone = await soon { ring.context?.isInPlace == false }
            // The snap goes by where its window was when the Ring opened, so it would leave the neighbours alone.
            checks.expect(gone && VerifySnapPreview.preview(f, ring.context, halves[1]).isEmpty,
                          "Neither outline stays once the window about to move has moved by itself, \(name)")
            set(f, 0, to: halves[0])
            checks.expect(await soon { ring.context?.isInPlace == true }, "Its outline is right again once it is back, \(name)")
            f.windows.remove(0)
            checks.expect(await soon { ring.context?.isInPlace == false }, "Its outline goes when it closes, \(name)")
            await ring.close()
        }
        let looks = OSAllocatedUnfairLock(initialState: 0), windows = VerifySnapPreview.fixture(halves)
        let f = ExecutorFixture(windows, rows: { looks.withLock { $0 += 1 }; return windows.windowServerRows() })
        defer { f.watchers.stop() }
        f.model.settings.splitRebalancesOnSnap = false
        let ring = SnapPreviewRing(f, windowOutline: false)
        await eventually { ring.finished }
        checks.expect(ring.finished && looks.withLock { $0 } == 0, "Nothing is looked at when neither outline can show")
    }

    private static func leavesABusyDisplayOut(_ checks: CheckList) async {
        let looks = OSAllocatedUnfairLock(initialState: 0)
        let (f, _) = slowSecondDisplay(rows: { windows in {
            let look = looks.withLock { $0 += 1; return $0 }
            let id = windows.windows[2].windowID!
            windows.state.withLock { $0.frames[id]!.origin.x = 3840 + CGFloat(look % 50) * 10 }
            return windows.windowServerRows()
        } }, holds: false)
        defer { f.watchers.stop() }
        let ring = SnapPreviewRing(f)
        let drawn = await soon { !VerifySnapPreview.preview(f, ring.context, halves[1]).isEmpty }
        let before = ring.all.count, seen = looks.withLock { $0 }
        await eventually { looks.withLock { $0 } > seen + 8 }
        checks.expect(drawn && ring.all.dropFirst(before).allSatisfy { !VerifySnapPreview.preview(f, $0, halves[1]).isEmpty },
                      "A window that never keeps still on another display doesn't take the outline away")
        checks.expect(VerifySnapPreview.preview(f, ring.context, ExecutorFixture.rect(3840, 1920)).isEmpty, "Its own display shows nothing")
        await ring.close()
    }

    private static func triesAgainAfterAFailedRead(_ checks: CheckList) async {
        for silent in [1, Int.max] {
            let windows = VerifySnapPreview.fixture(halves), asked = OSAllocatedUnfairLock(initialState: 0)
            let f = ExecutorFixture(windows, read: { window in
                guard window == windows.windows[1] else { return windows.read(window) }
                return asked.withLock { $0 += 1; return $0 } <= silent ? nil : windows.read(window)
            })
            defer { f.watchers.stop() }
            f.watchers.watch(windows.visible(), display: f.display)
            let ring = SnapPreviewRing(f)
            if silent == 1 {
                await eventually { !VerifySnapPreview.preview(f, ring.context, halves[1]).isEmpty }
                checks.expect(!VerifySnapPreview.preview(f, ring.context, halves[1]).isEmpty, "A window that missed one read is asked again")
            } else {
                let limit = SnapPreviewFollower.retries + 1
                await eventually { asked.withLock { $0 } >= limit }
                try? await Task.sleep(for: SnapPreviewFollower.interval * 8)
                checks.expect(asked.withLock { $0 } == limit, "A window that never answers is left alone after a few tries")
            }
            await ring.close()
        }
    }
}
