import AppKit
import os
import TesseraCore

/// While a mouse button is held, nothing joins, fills or starts up into place; it happens once the button is let go.
@MainActor
enum VerifyHeldMouse {
    private typealias Saved = VerifySavedSplits
    /// Held from the start, or pressed after a look read the windows and before it moves them.
    private enum Press: CaseIterable { case beforeLook, beforeMove }

    private final class Mouse {
        var held = true
        private var asked = 0
        private let press: Press
        init(_ press: Press) { self.press = press }
        func isDown() -> Bool {
            asked += 1
            return held && (press == .beforeLook || asked > 1)
        }
    }

    static func run() async throws {
        let checks = CheckList()
        for press in Press.allCases {
            await verifyJoin(press, checks)
            await verifyFill(press, checks)
            await verifyStartup(press, checks)
        }
        await verifyFillGivesUpWaiting(checks)
        for end in End.allCases { await verifyOneWait(end, checks) }
        for stops in [false, true] { await verifyReplacedWait(stops: stops, checks) }
        try checks.finish()
    }

    private enum End: String, CaseIterable {
        case lock = "locking the Mac", sleep = "sleep", command = "a newer command", space = "a Space change", release
    }

    /// Three apps open while the button is down: they share one wait for the display, and nothing moves once it is off.
    private static func verifyOneWait(_ end: End, _ checks: CheckList) async {
        let fixture = ClosePriorityFixture([(Saved.chat, Saved.rect(0, 1920)), (Saved.editor, Saved.rect(1920, 1920)),
                                            ("c", Saved.rect(100, 1200)), ("d", Saved.rect(200, 1200)), ("e", Saved.rect(300, 1200))],
                                           frontToBack: [0, 1], usable: Saved.usable)
        let new = fixture.windows[2...].prefix(end == .release ? 1 : 3), apps = Dictionary(uniqueKeysWithValues: fixture.windows.map { ($0.pid, $0.bundleID) })
        let onScreen = Dictionary(uniqueKeysWithValues: fixture.windows.map { ($0.pid, Set([$0.windowID!])) })
        let probe = SplitWatchers.ProcessProbe(onScreenWindows: { onScreen }, hiddenPIDs: { [] }, appInfo: { [last = new.last!.pid] in (apps[$0] ?? nil, false, $0 == last) })
        let space = OSAllocatedUnfairLock(initialState: UInt64(1))
        let (watchers, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: Saved.usable, probe: probe,
                                                                    space: { space.withLock { $0 } })
        defer { watchers.stop() }
        let key = display.id.storageKey
        model.settings.learnedSplits = [LearnedSplit(
            key: SplitKey(display: key, bundleIDs: [Saved.chat, Saved.editor, "c"]), slots: (0..<3).map {
                Slot(bundleID: fixture.windows[$0].bundleID!, rect: UnitRect(Saved.rect(CGFloat($0) * 1280, 1280), in: Saved.usable))
            }, updated: .now)]
        var held = true, asked = 0
        let away = OSAllocatedUnfairLock(initialState: false)
        watchers.mouseDown = { asked += 1; return held }
        watchers.attendance = .init(isAway: { away.withLock { $0 } }, idleSeconds: { 0 })
        watchers.watch(fixture.visible(), display: display)
        fixture.state.withLock { $0.frontToBack.insert(contentsOf: new, at: 0) }
        for window in new { watchers.joinSoon(pid: window.pid, launched: true) }
        try? await Task.sleep(for: .seconds(1.5))
        asked = 0
        try? await Task.sleep(for: .seconds(1))
        if end == .lock {
            checks.expect(watchers.pendingJoins.count == 3 && watchers.mouseWaits.count == 1 && asked <= 10,
                          "Three joins held up by the mouse button share one light wait (asked \(asked) times in a second)")
        }
        switch end {
        case .lock: away.withLock { $0 = true }
        case .sleep: NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)  // this process only
        case .command: watchers.windows.mutationContext.supersedeLayouts(on: [key])
        case .space: space.withLock { $0 = 2 }
        case .release: held = false
        }
        guard end != .release else {
            await eventually { watchers.pendingJoins.isEmpty && !fixture.state.withLock { $0.writes.isEmpty } }
            checks.expect(watchers.mouseWaits.isEmpty && !fixture.state.withLock { $0.writes.isEmpty },
                          "A join held up by the mouse button goes on once it is let go")
            return
        }
        await eventually { watchers.mouseWaits.isEmpty && watchers.pendingJoins.isEmpty }
        let ended = held && watchers.mouseWaits.isEmpty && watchers.pendingJoins.isEmpty
        held = false
        try? await Task.sleep(for: .seconds(1))
        checks.expect(ended && fixture.state.withLock { $0.writes.isEmpty },
                      "Waiting for the mouse button ends with \(end.rawValue), and nothing moves afterwards")
    }

    /// A join that could go to either display waits on the first, until a newer command there replaces its wait.
    private static func verifyReplacedWait(stops: Bool, _ checks: CheckList) async {
        let bounds = ClosePriorityFixture.usable
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [.init(number: 1, key: "a", bounds: bounds),
                                                  .init(number: 2, key: "b", bounds: bounds.offsetBy(dx: bounds.width, dy: 0))])
        }, workspaces: { ["a": 1, "b": 2] })
        let model = SettingsModel()
        let watchers = SplitWatchers(windows: WindowService(readFrame: { _ in nil }, writeFrame: { _, _, _ in false }, mutationContext: context),
                                     displays: DisplayService(settings: { model.settings }, displays: []), model: model)
        defer { watchers.stop() }
        var held = true
        watchers.mouseDown = { held }
        let ticket = context.capture()
        var ended: Bool?
        let either = Task { ended = await watchers.mouseReleased(on: ["a", "b"], ticket: ticket) }
        await eventually { watchers.mouseWaits["a"] != nil }
        if stops {
            watchers.stopMouseWaits()
            await eventually { ended != nil }
            checks.expect(ended == false && watchers.mouseWaits.isEmpty, "Stopping every wait doesn't send a join on to the next display")
        } else {
            context.supersedeLayouts(on: ["a"])
            let newer = context.capture()
            let second = Task { await watchers.mouseReleased(on: ["a"], ticket: newer) }
            await eventually { watchers.mouseWaits["b"] != nil || ended != nil }
            let movedOn = ended == nil && watchers.mouseWaits["b"] != nil
            held = false
            await either.value
            let released = await second.value
            checks.expect(movedOn && ended == true && released, "A join whose wait was replaced on one display goes on waiting on the next")
        }
        held = false
        await either.value
    }

    /// A fill's wait has a limit like its looks do; the ordinary retry takes it up after the button is let go.
    private static func verifyFillGivesUpWaiting(_ checks: CheckList) async {
        let usual = HandPause.limit
        HandPause.limit = .milliseconds(500)
        defer { HandPause.limit = usual }
        let fixture = ClosePriorityFixture([(Saved.chat, Saved.rect(0, 1200)), (Saved.editor, Saved.rect(1200, 1400)),
                                            ("fixture.third", Saved.rect(2600, 1240))], frontToBack: [0, 1, 2], usable: Saved.usable)
        let (watchers, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: Saved.usable)
        defer { watchers.stop() }
        let key = display.id.storageKey, mouse = Mouse(.beforeLook)
        model.settings.learnedSplits = [Saved.narrowSplit(key)]
        watchers.mouseDown = { mouse.isDown() }
        watchers.watch(fixture.visible(), display: display)
        fixture.remove(2)
        watchers.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[2].element)
        try? await Task.sleep(for: .seconds(2))
        checks.expect(watchers.pendingFills[key] == nil && fixture.state.withLock { $0.writes.isEmpty },
                      "A fill stops waiting for a button held past its time limit")
        mouse.held = false
        let expected = [Saved.rect(0, 400), Saved.rect(400, 3440)]
        await eventually {
            watchers.checkMissingWindows()  // the regular check's timer needs a run loop
            return Saved.matches(fixture, expected, first: 2)
        }
        checks.expect(Saved.matches(fixture, expected, first: 2), "The space is filled by a retry once the button is let go")
    }

    private static func verifyJoin(_ press: Press, _ checks: CheckList) async {
        let fixture = ClosePriorityFixture([(Saved.editor, Saved.rect(900, 2000)), (Saved.chat, Saved.rect(0, 1200))],
                                           frontToBack: [0], usable: Saved.usable)
        let old = fixture.windows[0], new = fixture.windows[1]
        let probe = SplitWatchers.ProcessProbe(
            onScreenWindows: { [old.pid: [old.windowID!], new.pid: [new.windowID!]] }, hiddenPIDs: { [] },
            appInfo: { ($0 == new.pid ? new.bundleID : old.bundleID, false, $0 == new.pid) })
        let (watchers, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: Saved.usable, probe: probe)
        model.settings.learnedSplits = [Saved.narrowSplit(display.id.storageKey)]
        fixture.state.withLock { $0.frontToBack = [new, old] }
        await verify("A window that opens", watchers, fixture, press, expected: [Saved.rect(400, 3440), Saved.rect(0, 400)], checks) {
            watchers.joinSoon(pid: new.pid, launched: true)
        }
    }

    private static func verifyFill(_ press: Press, _ checks: CheckList) async {
        let fixture = ClosePriorityFixture([(Saved.chat, Saved.rect(0, 1200)), (Saved.editor, Saved.rect(1200, 1400)),
                                            ("fixture.third", Saved.rect(2600, 1240))], frontToBack: [0, 1, 2], usable: Saved.usable)
        let (watchers, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: Saved.usable)
        let key = display.id.storageKey
        model.settings.learnedSplits = [Saved.narrowSplit(key)]
        watchers.watch(fixture.visible(), display: display)
        fixture.remove(2)
        await verify("The space a window leaves", watchers, fixture, press, expected: [Saved.rect(0, 400), Saved.rect(400, 3440)], checks) {
            watchers.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[2].element)
        }
    }

    private static func verifyStartup(_ press: Press, _ checks: CheckList) async {
        let fixture = ClosePriorityFixture([(Saved.editor, Saved.rect(1000, 2840)), (Saved.chat, Saved.rect(0, 2000))],
                                           frontToBack: [1, 0], usable: Saved.usable)
        let (watchers, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: Saved.usable)
        model.settings.learnedSplits = [Saved.narrowSplit(display.id.storageKey)]
        await verify("A split restored at startup", watchers, fixture, press, expected: [Saved.rect(400, 3440), Saved.rect(0, 400)], checks) {
            watchers.scheduleRestoration()
        }
    }

    private static func verify(_ what: String, _ watchers: SplitWatchers, _ fixture: ClosePriorityFixture, _ press: Press,
                               expected: [CGRect], _ checks: CheckList, begin: () -> Void) async {
        defer { watchers.stop() }
        let mouse = Mouse(press)
        watchers.mouseDown = { mouse.isDown() }
        begin()
        // Longer than the first look, and than a new window's one-second wait.
        try? await Task.sleep(for: .seconds(2.2))
        let waited = fixture.state.withLock { $0.writes.isEmpty }
        mouse.held = false
        await eventually { Saved.matches(fixture, expected, first: expected.count) }
        checks.expect(waited && Saved.matches(fixture, expected, first: expected.count),
                      "\(what) waits for a mouse button held \(press == .beforeLook ? "all along" : "just before the move")")
    }
}
