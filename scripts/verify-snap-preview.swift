import AppKit
import os
import TesseraCore

/// The neighbour preview against the real snap: for each arrangement, the frames previewed are the frames written.
@MainActor
enum VerifySnapPreview {
    static func run() async throws {
        let checks = CheckList()
        await matchesTheSnap(checks)
        await leavesATiledDisplay(checks)
        await verifyVacancies(checks)
        await showsNothingWhenUnsure(checks)
        await learnsAMinimumSize(checks)
        await readsOnceOffTheMainThread(checks)
        await showsASmallSizeOnceItWasTaken(checks)
        await forgetsSizesWhenAnAppQuits(checks)
        await VerifySnapFollowing.run(checks)
        await VerifySnapApps.run(checks)
        try checks.finish()
    }

    static let wide = ClosePriorityFixture.usable  // 3840 × 1000

    private static func slots(_ frames: [CGRect]) -> [(String, CGRect)] {
        frames.enumerated().map { ("fixture.\($0)", $1) }
    }

    static func fixture(_ frames: [CGRect], usable: CGRect = wide, minimumWidths: [Int: CGFloat] = [:]) -> ClosePriorityFixture {
        ClosePriorityFixture(slots(frames), frontToBack: Array(frames.indices), minimumWidths: minimumWidths, usable: usable)
    }

    /// What the Ring knows once every display has been read, or nil when no snap would move a neighbour.
    static func read(_ f: ExecutorFixture) async -> SnapPreviewContext? {
        let ring = SnapPreviewRing(f, windowOutline: false)
        await eventually { ring.finished || ring.context?.surroundings.groups.count == f.displays.displays.count }
        await ring.close()
        return ring.context
    }

    static func preview(_ f: ExecutorFixture, _ context: SnapPreviewContext?, _ goal: CGRect, changed: Set<String> = []) -> [CGRect] {
        context.map { f.executor.previewedNeighbours(for: goal, in: $0, displays: f.displays.displays, changed: changed) } ?? []
    }

    /// Snaps window 0 as the Ring does, and returns the frames of the others that moved.
    static func snap(_ f: ExecutorFixture, to goal: CGRect) async -> [CGRect] {
        let before = f.windows.windows.indices.map(f.frame)
        _ = await WindowMutationScope.$ticket.withValue(f.service.mutationContext.capture()) {
            await f.executor.place(f.windows.windows[0], current: before[0], goal: goal)
        }
        return before.indices.dropFirst().map(f.frame).enumerated().filter { !WindowService.near($1, before[$0 + 1]) }.map(\.element)
    }

    static func same(_ a: [CGRect], _ b: [CGRect]) -> Bool {
        let order = { (l: CGRect, r: CGRect) in (l.minX, l.minY) < (r.minX, r.minY) }
        return a.count == b.count && zip(a.sorted(by: order), b.sorted(by: order)).allSatisfy(WindowService.matches)
    }

    // MARK: - Checks

    private static func matchesTheSnap(_ checks: CheckList) async {
        func check(_ name: String, _ frames: [CGRect], to goal: CGRect, usable: CGRect = wide, gap: Double = 0,
                   tiled: Bool, secondDisplay: Bool = false, moving count: Int) async {
            let windows = fixture(frames, usable: usable)
            let f = ExecutorFixture(windows, secondDisplay: secondDisplay, gap: gap,
                                    visible: { display, _, _, retaining in windows.visible(on: display, retaining: retaining) })
            defer { f.watchers.stop() }
            if tiled { f.watchers.watch(windows.visible(on: f.display.frame, retaining: []), display: f.display) }
            let previewed = preview(f, await read(f), goal)
            let written = await snap(f, to: goal)
            checks.expect(previewed.count == count && same(previewed, written),
                          "The preview matches the snap: \(name)")
            if !same(previewed, written) { print("  previewed \(previewed)\n  written   \(written)") }
        }
        let rect = ExecutorFixture.rect
        let halves = [rect(0, 1920), rect(1920, 1920)]
        await check("two windows in sight", halves, to: rect(1920, 1920), tiled: false, moving: 1)
        await check("a tiled pair, snapped wider", halves, to: rect(0, 2560), tiled: true, moving: 1)
        await check("three tiled windows", [rect(0, 1280), rect(1280, 1280), rect(2560, 1280)], to: rect(0, 1920), tiled: true, moving: 2)
        func gapped(_ x: CGFloat, _ width: CGFloat) -> CGRect { CGRect(x: x, y: 0, width: width, height: 1000) }
        await check("a 20 pt gap", [gapped(0, 1910), gapped(1930, 1910)], to: gapped(0, 2550), gap: 20, tiled: true, moving: 1)
        await check("a stacked column", [rect(0, 1280), rect(1280, 1280), CGRect(x: 2560, y: 500, width: 1280, height: 500),
                                         CGRect(x: 2560, y: 0, width: 1280, height: 500)], to: rect(0, 1920), tiled: true, moving: 3)
        await check("a snap into a corner", halves, to: CGRect(x: 1920, y: 500, width: 1920, height: 500), tiled: true, moving: 1)
        let tall = CGRect(x: 0, y: 0, width: 1200, height: 2000)
        await check("a portrait display", [CGRect(x: 0, y: 1000, width: 1200, height: 1000), CGRect(x: 0, y: 0, width: 1200, height: 1000)],
                    to: CGRect(x: 0, y: 700, width: 1200, height: 1300), usable: tall, tiled: true, moving: 1)
        let away = halves + [rect(3840, 3840)]
        await check("a second display, closing the space left behind", away, to: rect(3840, 1920), tiled: true, secondDisplay: true, moving: 2)
        await check("a second display, from windows that aren't tiled", away, to: rect(3840, 1920), tiled: false, secondDisplay: true, moving: 1)
        await check("Maximise", halves, to: wide, tiled: true, moving: 0)
    }

    private static func leavesATiledDisplay(_ checks: CheckList) async {
        let rect = ExecutorFixture.rect
        let source = [rect(960, 960), rect(0, 960), rect(1920, 960), rect(2880, 960)]
        let goal = rect(3840, 1920)
        for scope in [SplitSnapRebalanceScope.tiledDisplays, .everyDisplay] {
            let before = scope == .tiledDisplays ? source + [rect(4000, 1200)] : source
            let windows = fixture(before)
            let f = ExecutorFixture(windows, secondDisplay: true, visible: { display, _, _, retained in
                windows.visible(on: display, retaining: retained)
            })
            defer { f.watchers.stop() }
            f.model.settings.splitSnapRebalanceScope = scope
            f.watchers.watch(windows.visible(on: f.display.frame, retaining: []), display: f.display)
            let outline = preview(f, await read(f), goal)
            let written = await snap(f, to: goal)
            let left = (1...3).map(f.frame).sorted { $0.minX < $1.minX }
            checks.expect(!written.isEmpty && same(outline, written) && f.frame(0) == goal
                          && left[0].minX == 0 && left[2].maxX == wide.maxX
                          && zip(left, left.dropFirst()).allSatisfy { $0.maxX == $1.minX }
                          && (before.count == 4 || f.frame(4) == before[4]),
                          "The source fills as previewed when the destination has no eligible group (\(scope))",
                          seen: ["outline \(outline), written \(written), left \(left)"])
            let undone = await f.undo()
            checks.expect(undone && before.indices.map(f.frame) == before,
                          "One Undo restores both displays after the source fills (\(scope))")
        }
    }

    private static func showsNothingWhenUnsure(_ checks: CheckList) async {
        let halves = [ExecutorFixture.rect(0, 1920), ExecutorFixture.rect(1920, 1920)], goal = ExecutorFixture.rect(0, 2560)
        func tiled(_ windows: ClosePriorityFixture, unread: (@Sendable () -> [CGRect])? = nil) -> ExecutorFixture {
            let f = ExecutorFixture(windows, unread: unread)
            f.watchers.watch(windows.visible(), display: f.display)
            return f
        }

        let changing = tiled(fixture(halves))
        let context = await read(changing)
        checks.expect(!preview(changing, context, goal).isEmpty, "A tiled neighbour is previewed")
        checks.expect(preview(changing, context, goal, changed: [changing.key]).isEmpty, "Nothing is previewed once the Ring changes the columns")
        changing.watchers.watch(Array(changing.windows.visible().prefix(1)), display: changing.display)
        checks.expect(preview(changing, context, goal).isEmpty, "Nothing is previewed once the tiled group changes")
        changing.watchers.stop()

        let moved = tiled(fixture(halves))
        let early = await read(moved)
        moved.space.withLock { $0 = 2 }
        _ = moved.service.mutationContext.capture()
        checks.expect(preview(moved, early, goal).isEmpty, "Nothing is previewed after a Space change")
        moved.watchers.stop()

        let hidden = fixture(halves)
        let silent = tiled(hidden)
        hidden.state.withLock { $0.frames[hidden.windows[1].windowID!] = nil }
        checks.expect(preview(silent, await read(silent), goal).isEmpty, "Nothing is previewed when a tiled window can't be read")
        silent.watchers.stop()

        let loose = ExecutorFixture(fixture(halves), unread: { [halves[1]] })
        checks.expect(preview(loose, await read(loose), goal).isEmpty, "Nothing is previewed when an app in sight doesn't answer")
        loose.watchers.stop()

        let excluded = tiled(fixture(halves))
        excluded.model.settings.autoTileExcludedBundleIDs = ["fixture.0"]
        checks.expect(preview(excluded, await read(excluded), goal).isEmpty, "Nothing is previewed for an app that is never auto-tiled")
        excluded.model.settings.autoTileExcludedBundleIDs = []
        excluded.model.settings.splitRebalancesOnSnap = false
        checks.expect(preview(excluded, await read(excluded), goal).isEmpty, "Nothing is previewed with rebalancing off")
        excluded.watchers.stop()
    }

    /// macOS doesn't say what an app's minimum is, so the first refusal teaches it.
    private static func learnsAMinimumSize(_ checks: CheckList) async {
        let halves = [ExecutorFixture.rect(0, 1920), ExecutorFixture.rect(1920, 1920)], goal = ExecutorFixture.rect(0, 2560)
        let f = ExecutorFixture(fixture(halves, minimumWidths: [1: 1800]))
        defer { f.watchers.stop() }
        f.watchers.watch(f.windows.visible(), display: f.display)
        _ = await snap(f, to: goal)
        f.windows.state.withLock { state in
            for (window, frame) in zip(f.windows.windows, halves) {
                state.frames[window.windowID!] = CoordinateSpace.toAX(frame, primaryHeight: f.windows.usable.height)
            }
        }
        f.watchers.watch(f.windows.visible(), display: f.display)
        checks.expect(preview(f, await read(f), goal).isEmpty, "A neighbour that refused the size before isn't previewed at it")
        let written = await snap(f, to: goal)
        checks.expect(!written.contains { $0.width < 1800 }, "The snap doesn't write it either")
    }

    /// Below what ordinary apps take, nothing is promised until the window has been that small once. On a laptop a first
    /// half is above that and a first third isn't.
    private static func showsASmallSizeOnceItWasTaken(_ checks: CheckList) async {
        func rect(_ x: CGFloat, _ width: CGFloat) -> CGRect { CGRect(x: x, y: 0, width: width, height: 950) }
        let full = rect(0, 1512), half = rect(756, 756), third = rect(1008, 504)
        // The default smallest tile is 640 pt wide, so a third is only ever offered with a smaller one.
        let windows = fixture([full, full], usable: full)
        let f = ExecutorFixture(windows, layout: GroupLayoutSettings(minimumTileWidth: 400, minimumTileHeight: 300),
                                visible: { _, _, _, _ in windows.visible(retaining: windows.windows) })
        defer { f.watchers.stop() }
        checks.expect(preview(f, await read(f), rect(0, 756)) == [half], "A first shrink to half of a laptop display is previewed")
        f.watchers.watch(windows.visible(retaining: windows.windows), display: f.display)
        checks.expect(await snap(f, to: rect(0, 756)) == [half], "The snap does the same")
        checks.expect(preview(f, await read(f), rect(0, 1008)).isEmpty, "A first shrink to a third of it isn't previewed")
        checks.expect(await snap(f, to: rect(0, 1008)) == [third], "The snap does shrink it")
        _ = await snap(f, to: rect(0, 756))
        checks.expect(preview(f, await read(f), rect(0, 1008)) == [third], "It is previewed at a third from then on")
    }

    /// A minimum learnt from one run of an app says nothing about the next.
    private static func forgetsSizesWhenAnAppQuits(_ checks: CheckList) async {
        let f = ExecutorFixture(fixture([ExecutorFixture.rect(0, 1920), ExecutorFixture.rect(1920, 1920)]))
        defer { f.watchers.stop() }
        // Tessera's own process stands in for the app: the workspace only announces real ones.
        let app = NSRunningApplication.current, small = CGSize(width: 1000, height: 1000)
        func window(_ id: CGWindowID) -> WindowRef {
            WindowRef(element: f.windows.windows[0].element, pid: app.processIdentifier, windowID: id, bundleID: "fixture.quits")
        }
        func refuses(_ id: CGWindowID) async -> Bool { await !f.service.limits(of: window(id)).allow(small) }
        await f.service.learn(window(390_000), asked: small, landed: CGSize(width: 1800, height: 1000))
        let (own, sibling) = (await refuses(390_000), await refuses(390_001))
        checks.expect(own && sibling, "A refusal counts for the window and for the app's next one")
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didTerminateApplicationNotification, object: NSWorkspace.shared,
                                                   userInfo: [NSWorkspace.applicationUserInfoKey: app])
        await eventually { let (own, sibling) = (await refuses(390_000), await refuses(390_001)); return !own && !sibling }
        let (after, next) = (await refuses(390_000), await refuses(390_001))
        checks.expect(!after && !next, "Its refusals go when the app quits")

        var history = WindowSizeHistory()
        func other(_ index: Int) -> WindowRef {
            WindowRef(element: f.windows.windows[0].element, pid: pid_t(900_000 + index), windowID: CGWindowID(400_000 + index), bundleID: nil)
        }
        for index in 0...500 { history.learn(other(index), asked: small, landed: CGSize(width: 1800, height: 1000)) }
        let neighbour = WindowRef(element: f.windows.windows[0].element, pid: 900_000, windowID: 1, bundleID: nil)
        checks.expect(history.limits(of: neighbour) == WindowSizeLimits() && history.limits(of: other(500)) != WindowSizeLimits(),
                      "What is remembered about apps is bounded too")
    }

    /// Reads happen when the Ring opens. Following the pointer reads nothing, and stays far under a frame (8.3 ms at 120 Hz).
    private static func readsOnceOffTheMainThread(_ checks: CheckList) async {
        let windows = fixture([ExecutorFixture.rect(0, 960), ExecutorFixture.rect(960, 960), ExecutorFixture.rect(1920, 960),
                               ExecutorFixture.rect(2880, 960), ExecutorFixture.rect(3840, 1920), ExecutorFixture.rect(5760, 1920)])
        let reads = OSAllocatedUnfairLock(initialState: (all: 0, onMain: 0))
        let f = ExecutorFixture(windows, secondDisplay: true, read: { window in
            reads.withLock { $0.all += 1; if Thread.isMainThread { $0.onMain += 1 } }
            return windows.read(window)
        }, visible: { display, _, _, retaining in windows.visible(on: display, retaining: retaining) })
        defer { f.watchers.stop() }
        f.watchers.watch(windows.visible(on: f.display.frame, retaining: []), display: f.display)
        let before = reads.withLock { $0 }
        let context = await read(f)
        let opened = reads.withLock { $0 }
        checks.expect(opened.all > before.all && opened.onMain == before.onMain, "Opening the Ring reads neighbours off the main thread")
        let goals = [ExecutorFixture.rect(0, 1920), ExecutorFixture.rect(3840, 1920), ExecutorFixture.rect(1920, 1920), ExecutorFixture.rect(5760, 1920)]
        let shown = goals.map { preview(f, context, $0).count }
        let clock = ContinuousClock()
        var times = (0..<4000).map { index in clock.measure { _ = preview(f, context, goals[index % goals.count]) } }
        times.sort()
        let (median, worst) = (times[times.count / 2], times[times.count * 99 / 100])
        print("INFO: neighbour preview per pointer move, 6 windows on 2 displays: median \(median), 99th percentile \(worst), neighbours shown \(shown)")
        checks.expect(shown.contains { $0 > 0 }, "The timing covers selections that move neighbours")
        checks.expect(reads.withLock { $0.all } == opened.all, "Following the pointer reads no window")
        checks.expect(median < .milliseconds(1), "Following the pointer costs under 1 ms")
    }
}

private extension WindowService {
    func learn(_ window: WindowRef, asked: CGSize, landed: CGSize) { sizes.learn(window, asked: asked, landed: landed) }
    func limits(of window: WindowRef) -> WindowSizeLimits { sizes.limits(of: window) }
}
