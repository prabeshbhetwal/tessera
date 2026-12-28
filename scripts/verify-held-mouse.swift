import AppKit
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
        try checks.finish()
    }

    /// A fill's wait has a limit like its looks do; the ordinary retry takes it up after the button is let go.
    private static func verifyFillGivesUpWaiting(_ checks: CheckList) async {
        let usual = SplitWatchers.mouseWaitLimit
        SplitWatchers.mouseWaitLimit = .milliseconds(500)
        defer { SplitWatchers.mouseWaitLimit = usual }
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
