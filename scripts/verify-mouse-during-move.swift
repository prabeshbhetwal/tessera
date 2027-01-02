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
    /// What happens once a join has given up waiting for the button.
    private enum LateHand: CaseIterable { case holds, dragsNew, dragsOld }

    static func run() async throws {
        let checks = CheckList()
        for hand in Hand.allCases { await verifyRetriedJoin(hand, checks) }
        for hand in LateHand.allCases { await verifyJoinPastItsLimit(hand, checks) }
        for drags in [false, true] {
            for duration in [0, 0.2] { await verifyQueuedFirstWrite(drags: drags, duration: duration, checks) }
        }
        for dragsNew in [false, true] { await verifyStoppedJoinGoesBack(dragsNew: dragsNew, checks) }
        await verifyFollow(checks)
        await verifyMovedAgainBeforeFollowing(checks)
        await verifyRefusedFollowEnds(checks)
        for answersAgain in [true, false] { await verifyUnansweredLook(answersAgain: answersAgain, checks) }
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

    /// The button is held past the join's limit, and a window is dragged only after that.
    private static func verifyJoinPastItsLimit(_ hand: LateHand, _ checks: CheckList) async {
        let usual = HandPause.limit
        HandPause.limit = .milliseconds(300)
        defer { HandPause.limit = usual }
        let fixture = ClosePriorityFixture([(Saved.editor, Saved.rect(900, 2000)), (Saved.chat, Saved.rect(0, 1200))],
                                           frontToBack: [0], usable: Saved.usable)
        let old = fixture.windows[0], new = fixture.windows[1], mouse = Mouse(), oldFrame = fixture.read(old)
        let probe = SplitWatchers.ProcessProbe(
            onScreenWindows: { [old.pid: [old.windowID!], new.pid: [new.windowID!]] }, hiddenPIDs: { [] },
            appInfo: { ($0 == new.pid ? new.bundleID : old.bundleID, false, $0 == new.pid) })
        let (watchers, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: Saved.usable, probe: probe) { goal, window, crossing in
            if window == new, mouse.press(if: true) { return false }
            return fixture.write(goal, window, crossing)
        }
        defer { watchers.stop() }
        watchers.mouseDown = { mouse.held }
        model.settings.learnedSplits = [Saved.narrowSplit(display.id.storageKey)]
        fixture.state.withLock { $0.frontToBack = [new, old] }
        watchers.joinSoon(pid: new.pid, launched: true)
        await eventually { mouse.pressed }
        try? await Task.sleep(for: .seconds(1.5))
        let dragged = CoordinateSpace.toAX(Saved.rect(500, 1500), primaryHeight: Saved.usable.height)
        if hand != .holds { fixture.state.withLock { $0.frames[(hand == .dragsOld ? old : new).windowID!] = dragged } }
        try? await Task.sleep(for: .milliseconds(300))
        mouse.release()
        await eventually { watchers.pendingJoins.isEmpty }
        switch hand {
        case .holds:
            checks.expect(Saved.matches(fixture, [Saved.rect(400, 3440), Saved.rect(0, 400)]),
                          "A join that gave up waiting for the mouse is taken up again when no window was moved")
        case .dragsNew:
            checks.expect(mouse.pressed && fixture.read(new) == dragged && fixture.read(old) == oldFrame,
                          "A new window dragged after its join gave up waiting stays where it was put")
        case .dragsOld:
            checks.expect(mouse.pressed && fixture.read(old) == dragged && fixture.read(new)?.width == 1200,
                          "A window already there, dragged after a join gave up waiting, stays where it was put")
        }
    }

    /// Two windows of one slow app: the button goes down while the second window's first write waits behind the first's.
    private static func verifyQueuedFirstWrite(drags: Bool, duration: Double, _ checks: CheckList) async {
        let rect = VerifyClosePriority.rect, mouse = Mouse(), first = OSAllocatedUnfairLock(initialState: WindowRef?.none)
        let fixture = ClosePriorityFixture([("a", rect(0, 1920)), ("b", rect(1920, 1920))], frontToBack: [0, 1], sharesApp: true)
        let (watchers, _, _) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: fixture.usable, write: { goal, window, crossing in
            if mouse.press(if: true) {
                first.withLock { $0 = window }
                Thread.sleep(forTimeInterval: 0.4)
            } else if first.withLock({ $0 }) != window {
                mouse.count()
            }
            return fixture.write(goal, window, crossing)
        })
        defer { watchers.stop() }
        HandPause.anyButtonDown = { mouse.held }
        defer { HandPause.anyButtonDown = { false } }
        let before = fixture.windows.map { fixture.read($0)! }, goals = [rect(0, 1000), rect(1000, 2840)]
        let moving = Task {
            await WindowMutationScope.$handPause.withValue(HandPause(mouseDown: { mouse.held })) {
                await watchers.windows.moveTogetherDetailed(
                    zip(fixture.windows, goals).map { (window: $0, goal: $1) }, primaryHeight: fixture.usable.height,
                    duration: duration, undoingIfRefused: [rect(0, 1920), rect(1920, 1920)])
            }
        }
        await eventually { mouse.pressed }
        try? await Task.sleep(for: .seconds(1))
        let waited = mouse.pressed && mouse.writesWhileHeld == 0
        let moved = first.withLock { $0 } == fixture.windows[0] ? 0 : 1, queued = 1 - moved
        let dragged = CoordinateSpace.toAX(rect(700, 1500), primaryHeight: fixture.usable.height)
        if drags { fixture.state.withLock { $0.frames[fixture.windows[queued].windowID!] = dragged } }
        mouse.release()
        _ = await moving.value
        let how = duration == 0 ? "" : " with animations on"
        if drags {
            checks.expect(waited && fixture.read(fixture.windows[queued]) == dragged && fixture.read(fixture.windows[moved]) == before[moved],
                          "A window dragged while its first write is queued stays where it was put, and the other goes back\(how)")
        } else {
            checks.expect(waited && matches(fixture, goals), "A queued first write waits for the mouse button\(how)")
        }
    }

    /// The new window refuses its first write after both old ones moved over, and one of the three is dragged meanwhile.
    private static func verifyStoppedJoinGoesBack(dragsNew: Bool, _ checks: CheckList) async {
        let third = "fixture.third", halves = [Saved.rect(0, 1920), Saved.rect(1920, 1920)]
        let fixture = ClosePriorityFixture([(Saved.editor, halves[0]), (third, halves[1]), (Saved.chat, Saved.rect(0, 1200))],
                                           frontToBack: [0, 1], usable: Saved.usable)
        let new = fixture.windows[2], neighbour = fixture.windows[1], mouse = Mouse()
        let onScreen = Dictionary(uniqueKeysWithValues: fixture.windows.map { ($0.pid, Set([$0.windowID!])) })
        let apps = Dictionary(uniqueKeysWithValues: fixture.windows.map { ($0.pid, $0.bundleID) })
        let probe = SplitWatchers.ProcessProbe(onScreenWindows: { onScreen }, hiddenPIDs: { [] },
                                               appInfo: { (apps[$0] ?? nil, false, $0 == new.pid) })
        let (watchers, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: Saved.usable, probe: probe) { goal, window, crossing in
            if window == new, mouse.press(if: true) { return false }
            if window != new, goal.width == 1920 { mouse.count() }  // a way back
            return fixture.write(goal, window, crossing)
        }
        defer { watchers.stop() }
        watchers.mouseDown = { mouse.held }
        let key = display.id.storageKey, rects = [Saved.rect(840, 1500), Saved.rect(2340, 1500), Saved.rect(0, 840)]
        model.settings.learnedSplits = [LearnedSplit(
            key: SplitKey(display: key, bundleIDs: [Saved.editor, third, Saved.chat]),
            slots: zip(fixture.windows, rects).map { Slot(bundleID: $0.bundleID!, rect: UnitRect($1, in: Saved.usable)) }, updated: .now)]
        watchers.watch(fixture.visible(), display: display)
        fixture.state.withLock { $0.frontToBack.insert(new, at: 0) }
        watchers.joinSoon(pid: new.pid, launched: true)
        await eventually { mouse.pressed && fixture.state.withLock { $0.writes.count } == 2 }
        try? await Task.sleep(for: .seconds(1))
        let hand = fixture.windows[dragsNew ? 2 : 0]
        let dragged = CoordinateSpace.toAX(Saved.rect(500, 1700), primaryHeight: Saved.usable.height)
        fixture.state.withLock { $0.frames[hand.windowID!] = dragged }
        try? await Task.sleep(for: .milliseconds(300))
        let waited = mouse.pressed && mouse.writesWhileHeld == 0
        mouse.release()
        await eventually { watchers.pendingJoins.isEmpty }
        func stands(_ window: WindowRef, _ frame: CGRect) -> Bool {
            fixture.read(window).map { WindowService.matches($0, CoordinateSpace.toAX(frame, primaryHeight: Saved.usable.height)) } == true
        }
        let back = stands(neighbour, halves[1]) && (!dragsNew || stands(fixture.windows[0], halves[0]))
        checks.expect(waited && fixture.read(hand) == dragged && back,
                      "\(dragsNew ? "Both windows go" : "The other window goes") back once the button is up when a hand move stops a join, not the one moved")
        let watched = watchers.watchers[key]?.watched ?? []
        checks.expect(dragsNew ? watched.count == 2 && !watched.contains(new) : watched.isEmpty,
                      dragsNew ? "The group is still watched when a hand move stops a join" : "A group whose own window was moved during a join is let go")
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

    /// A neighbour that never takes its new size is asked twice, not once a second for ever.
    private static func verifyRefusedFollowEnds(_ checks: CheckList) async {
        let fixture = halves(), asked = OSAllocatedUnfairLock(initialState: 0)
        let (owner, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: fixture.usable) { goal, window, crossing in
            guard window == fixture.windows[1] else { return fixture.write(goal, window, crossing) }
            asked.withLock { $0 += 1 }
            return false
        }
        defer { owner.stop() }
        var dragging = true, passes = 0
        let watcher = SplitWatcher(windows: owner.windows, displays: owner.displays, model: model, mouseButtonsPressed: { dragging })
        defer { watcher.stop() }
        watcher.onReflowBegan = { passes += 1 }
        watcher.watch(fixture.visible(), display: display)
        let hand = fixture.windows[0]
        fixture.state.withLock { $0.frames[hand.windowID!]?.size.width = 2200 }
        watcher.handle(kAXResizedNotification, element: hand.element)
        dragging = false
        await eventually { passes > 0 && !watcher.isBusy && watcher.handWindow == nil }
        let ended = passes
        try? await Task.sleep(for: .milliseconds(1_500))
        checks.expect(ended == 2 && passes == 2 && asked.withLock { $0 } > 0 && !watcher.isBusy && watcher.handWindow == nil,
                      "A neighbour that refuses to follow is asked twice, then left alone")
        checks.expect(watcher.baseline.first { $0.window == hand }?.frame.width == 2200, "And the next change is measured from where the windows stand")
    }

    /// An app that doesn't answer hides the group from a look. The group is kept either way.
    private static func verifyUnansweredLook(answersAgain: Bool, _ checks: CheckList) async {
        let fixture = halves(), silent = OSAllocatedUnfairLock(initialState: true), all = fixture.visible()
        let (owner, model, display) = VerifySplitReopen.makeWatchers(
            fixture: fixture, usable: fixture.usable, unread: { silent.withLock { $0 } ? [VerifyClosePriority.rect(1920, 1920)] : [] })
        defer { owner.stop() }
        var dragging = true, departed = false, ended = false
        let watcher = SplitWatcher(windows: owner.windows, displays: owner.displays, model: model, mouseButtonsPressed: { dragging })
        defer { watcher.stop() }
        watcher.onManualDeparture = { departed = true }
        watcher.onEnded = { ended = true }
        watcher.watch(all, display: display)
        let hand = fixture.windows[0]
        fixture.state.withLock {
            $0.frames[hand.windowID!]?.size.width = 2200
            $0.frontToBack.removeAll { $0 == fixture.windows[1] }
        }
        watcher.handle(kAXResizedNotification, element: hand.element)
        dragging = false
        await eventually { watcher.unansweredLooks > 0 }
        if answersAgain {
            fixture.state.withLock { $0.frontToBack = fixture.windows }
            silent.withLock { $0 = false }
        }
        for _ in 0..<160 where watcher.isBusy || watcher.handWindow != nil { try? await Task.sleep(for: .milliseconds(50)) }
        let kept = !departed && !ended && watcher.watched.count == 2 && !watcher.isBusy
        if answersAgain {
            checks.expect(kept && matches(fixture, [VerifyClosePriority.rect(0, 2200), VerifyClosePriority.rect(2200, 1640)]),
                          "The neighbour follows once a silent app answers again")
        } else {
            checks.expect(kept && watcher.baseline.map(\.frame) == all.map(\.frame), "A group hidden by a silent app is kept, and no longer looked at")
        }
    }

    private static func verifyTileDoesNotWait(_ checks: CheckList) async {
        let fixture = ExecutorFixture(ClosePriorityFixture([(Saved.chat, ExecutorFixture.rect(0, 1200)), (Saved.editor, ExecutorFixture.rect(900, 2000))],
                                                           frontToBack: [0, 1]))
        defer { fixture.watchers.stop() }
        fixture.watchers.mouseDown = { true }
        HandPause.anyButtonDown = { true }
        defer { HandPause.anyButtonDown = { false } }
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
