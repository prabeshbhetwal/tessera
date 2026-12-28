import AppKit
import os
import TesseraCore

/// A mouse button pressed once an automatic move is under way: its later writes wait for release, and leave the windows
/// alone when one was moved by hand meanwhile. The user's own commands never wait.
@MainActor
enum VerifyMouseDuringMove {
    private typealias Saved = VerifySavedSplits

    /// Pressed as the chosen write arrives; every write after that is counted until release.
    private final class Mouse: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (held: false, pressed: false, writes: 0))
        var held: Bool { state.withLock { $0.held } }
        var pressed: Bool { state.withLock { $0.pressed } }
        var writesWhileHeld: Int { state.withLock { $0.writes } }
        func release() { state.withLock { $0.held = false } }
        /// True for the write that comes with the press.
        func press(if wanted: Bool) -> Bool {
            state.withLock { state in
                guard wanted, !state.pressed else { return false }
                (state.held, state.pressed) = (true, true)
                return true
            }
        }
        func count() { state.withLock { if $0.held { $0.writes += 1 } } }
    }

    private enum Hand: CaseIterable { case holds, drags, dragsQuickly }

    static func run() async throws {
        let checks = CheckList()
        for hand in Hand.allCases { await verifyRetriedJoin(hand, checks) }
        await verifyFollow(checks)
        await verifyMovedAgainBeforeFollowing(checks)
        await verifyTileDoesNotWait(checks)
        try checks.finish()
    }

    /// The new window refuses its first write, and the button goes down before it is asked again.
    private static func verifyRetriedJoin(_ hand: Hand, _ checks: CheckList) async {
        let fixture = ClosePriorityFixture([(Saved.editor, Saved.rect(900, 2000)), (Saved.chat, Saved.rect(0, 1200))],
                                           frontToBack: [0], usable: Saved.usable)
        let old = fixture.windows[0], new = fixture.windows[1], mouse = Mouse()
        let probe = SplitWatchers.ProcessProbe(
            onScreenWindows: { [old.pid: [old.windowID!], new.pid: [new.windowID!]] }, hiddenPIDs: { [] },
            appInfo: { ($0 == new.pid ? new.bundleID : old.bundleID, false, $0 == new.pid) })
        let (watchers, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: Saved.usable, probe: probe) { goal, window, crossing in
            if window == new {
                if mouse.press(if: true) { return false }
                mouse.count()
            }
            return fixture.write(goal, window, crossing)
        }
        defer { watchers.stop() }
        watchers.mouseDown = { mouse.held }
        model.settings.learnedSplits = [Saved.narrowSplit(display.id.storageKey)]
        fixture.state.withLock { $0.frontToBack = [new, old] }
        watchers.joinSoon(pid: new.pid, launched: true)
        await eventually { mouse.pressed }
        try? await Task.sleep(for: hand == .dragsQuickly ? .milliseconds(100) : .seconds(1))
        let waited = mouse.pressed && mouse.writesWhileHeld == 0
        let dragged = CoordinateSpace.toAX(Saved.rect(500, 1500), primaryHeight: Saved.usable.height)
        if hand != .holds { fixture.state.withLock { $0.frames[old.windowID!] = dragged } }
        mouse.release()
        await eventually { watchers.pendingJoins.isEmpty }
        if hand != .holds {
            checks.expect(waited && fixture.read(old) == dragged && fixture.read(new)?.width == 1200,
                          "A window dragged\(hand == .dragsQuickly ? " quickly" : "") while a join waits to ask again stays where it was put, and the join ends")
        } else {
            checks.expect(waited && Saved.matches(fixture, [Saved.rect(400, 3440), Saved.rect(0, 400)]),
                          "A join asks a window that refused again only once the button is let go")
        }
    }

    /// The neighbour keeps more than its share, so the dragged edge has to come back: a second round of writes.
    private static func verifyFollow(_ checks: CheckList) async {
        let mouse = Mouse()
        let fixture = halves(minimumWidths: [1: 744])
        await reflow(fixture, dragged: 3400, pressed: { mouse.held }) { goal, window, crossing in
            // The neighbour's own correction belongs to the write under way; the next round moves the dragged window.
            if !mouse.press(if: window == fixture.windows[1]), window == fixture.windows[0], goal.width != 3400 { mouse.count() }
            return fixture.write(goal, window, crossing)
        } during: { _ in
            await eventually { mouse.pressed }
            try? await Task.sleep(for: .milliseconds(600))
            checks.expect(mouse.pressed && mouse.writesWhileHeld == 0, "Nothing follows a neighbour that kept its size while a button is held")
            mouse.release()
        }
        checks.expect(matches(fixture, [VerifyClosePriority.rect(0, 3096), VerifyClosePriority.rect(3096, 744)]),
                      "The dragged edge comes back once the button is let go")
    }

    /// The edge moves on between the look that measured it and the move that follows it.
    private static func verifyMovedAgainBeforeFollowing(_ checks: CheckList) async {
        let fixture = halves()
        await reflow(fixture, dragged: 2200, pressed: { false }, write: fixture.write) { watcher in
            var first = true
            watcher.onReflowBegan = {
                if first { fixture.state.withLock { $0.frames[fixture.windows[0].windowID!]?.size.width = 2600 } }
                first = false
            }
        }
        checks.expect(matches(fixture, [VerifyClosePriority.rect(0, 2600), VerifyClosePriority.rect(2600, 1240)]),
                      "A window resized again just before its neighbours follow keeps its new size")
    }

    private static func verifyTileDoesNotWait(_ checks: CheckList) async {
        let fixture = ExecutorFixture(ClosePriorityFixture([(Saved.chat, ExecutorFixture.rect(0, 1200)), (Saved.editor, ExecutorFixture.rect(900, 2000))],
                                                           frontToBack: [0, 1]))
        defer { fixture.watchers.stop() }
        fixture.watchers.mouseDown = { true }
        let began = ContinuousClock.now
        let tiled = (try? await fixture.executor.tile(.index(1), evenly: true, source: .automation))?.ok == true
        checks.expect(tiled && fixture.frame(0).width == 1920 && fixture.frame(1).width == 1920 && ContinuousClock.now - began < HandPause.limit / 2,
                      "A Tile the user asked for doesn't wait for the mouse button")
    }

    private static func matches(_ fixture: ClosePriorityFixture, _ expected: [CGRect]) -> Bool {
        let landed = fixture.windows.map { CoordinateSpace.fromAX(fixture.read($0)!, primaryHeight: fixture.usable.height) }
        let fits = zip(landed, expected).allSatisfy { WindowService.matches($0, $1) }
        if !fits { print("landed \(landed)") }
        return fits
    }

    private static func halves(minimumWidths: [Int: CGFloat] = [:]) -> ClosePriorityFixture {
        ClosePriorityFixture([("a", VerifyClosePriority.rect(0, 1920)), ("b", VerifyClosePriority.rect(1920, 1920))],
                             frontToBack: [0, 1], minimumWidths: minimumWidths)
    }

    /// Drags the divider between two halves to `edge` and waits until the neighbour has followed.
    private static func reflow(_ fixture: ClosePriorityFixture, dragged edge: CGFloat, pressed: @escaping () -> Bool,
                               write: @escaping ExecutorFixture.Write, during: (SplitWatcher) async -> Void) async {
        let (owner, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: fixture.usable, write: write)
        defer { owner.stop() }
        var dragging = true
        let watcher = SplitWatcher(windows: owner.windows, displays: owner.displays, model: model, mouseButtonsPressed: { dragging || pressed() })
        defer { watcher.stop() }
        watcher.watch(fixture.visible(), display: display)
        var followed = false
        watcher.onHelpEvent = { if $0.undoMarker != nil { followed = true } }
        let hand = fixture.windows[0]
        fixture.state.withLock { $0.frames[hand.windowID!]?.size.width = edge }
        watcher.handle(kAXResizedNotification, element: hand.element)
        dragging = false
        await during(watcher)
        await eventually { followed && !watcher.isBusy && watcher.handWindow == nil }
    }
}
