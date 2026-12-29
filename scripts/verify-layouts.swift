import AppKit
import os
import TesseraCore

/// Named layouts through the real `CommandExecutor`: what moves, what is skipped and why, and one Undo (PRO-203).
@MainActor
enum VerifyLayouts {
    private typealias Fixture = ExecutorFixture
    static let browser = "fixture.browser", editor = "fixture.editor", chat = "fixture.chat"
    private static let rect = Fixture.rect

    static func run() async throws {
        let checks = CheckList()
        await sameAppAndOneUndo(checks)
        await twoDisplaysAndUnplugged(checks)
        await missingApp(checks)
        await sizeLimitAndRefusal(checks)
        await automaticTilingTakesTheResult(checks)
        await undoGivesBackTheGroup(checks)
        await savesAndUpdates(checks)
        await leavesExcludedAndUnlistedAlone(checks)
        await undoWhileReading(checks)
        await undoWhileMoving(checks)
        await displayLeavesWhileReading(checks)
        await whoMayAsk(checks)
        await undoFromTheCard(checks)
        try checks.finish()
    }

    /// Three windows, two of them the browser's, out of place.
    static func scrambled(minimumWidths: [Int: CGFloat] = [:]) -> ClosePriorityFixture {
        ClosePriorityFixture([(browser, rect(2700, 900)), (editor, rect(100, 1500)), (browser, rect(1700, 900))],
                             frontToBack: [0, 1, 2], minimumWidths: minimumWidths)
    }

    static func add(_ name: String, _ places: [(String, CGRect)], to fixture: ExecutorFixture) {
        let all = [fixture.display] + [fixture.second].compactMap { $0 }
        fixture.model.settings.namedLayouts.append(NamedLayout(name: name, places: places.map { bundleID, frame in
            WindowPlace(bundleID: bundleID, frame: frame, on: all.last { $0.frame.minX <= frame.minX }!)!
        }))
    }

    private static let coding = [(editor, rect(0, 1920)), (browser, rect(1920, 960)), (browser, rect(2880, 960))]

    static func frames(_ fixture: ExecutorFixture) -> [CGRect] { fixture.windows.windows.indices.map(fixture.frame) }

    private static func apply(_ name: String, _ fixture: ExecutorFixture, source: CommandSource = .menu) async -> CommandResult {
        await fixture.executor.execute(.applyLayout(name: name), source: source)
    }

    private static func sameAppAndOneUndo(_ checks: CheckList) async {
        for paused in [false, true] {
            let fixture = Fixture(scrambled()), before = frames(fixture)
            defer { fixture.watchers.stop() }
            fixture.watchers.setPaused(paused)
            var events: [HelpEvent] = []
            fixture.executor.onEvent = { events.append($0) }
            add("Coding", coding, to: fixture)
            let result = await apply("coding", fixture, source: .hotkey)
            let state = paused ? "Paused: " : ""
            checks.expect(result.ok && result.message == "Coding: 3 windows in place", "\(state)Applying a layout says what it did: \(result.message ?? "nothing")")
            checks.expect(frames(fixture) == [rect(2880, 960), rect(0, 1920), rect(1920, 960)],
                          "\(state)Two windows of one app each take the nearer of its two places")
            var recorded = false
            if case .arranged? = events.last?.kind { recorded = events.last?.undoMarker != nil }
            checks.expect(recorded && events.count == 1, "\(state)What Just Happened? hears about it once, with its Undo")
            let again = await apply("Coding", fixture)
            checks.expect(again.ok && again.message == "Coding: everything is already in place", "\(state)Applying it again says nothing needed to move")
            let undone = await fixture.undo()
            checks.expect(undone && frames(fixture) == before, "\(state)One Undo puts every window back")
            checks.expect(await !fixture.undo(), "\(state)That was the only step")
        }
    }

    private static func twoDisplaysAndUnplugged(_ checks: CheckList) async {
        let fixture = Fixture(scrambled(), secondDisplay: true), before = frames(fixture)
        defer { fixture.watchers.stop() }
        add("Wide", [(editor, rect(3840, 3840)), (browser, rect(0, 1920)), (browser, rect(1920, 1920))], to: fixture)
        var result = await apply("Wide", fixture)
        checks.expect(result.message == "Wide: 3 windows in place" && fixture.frame(1) == rect(3840, 3840),
                      "A layout fills two displays at once")
        checks.expect(await fixture.undo() && frames(fixture) == before, "One Undo brings windows back from both displays")
        fixture.unplugSecond()
        result = await apply("Wide", fixture)
        checks.expect(result.ok && result.message == "Wide: 2 of 3 windows in place · 1 skipped: fixture.editor’s display isn’t connected",
                      "A place on a missing display is skipped, and says so: \(result.message ?? "nothing")")
        checks.expect(fixture.frame(1) == before[1], "The window for that display stays where it is")
    }

    private static func missingApp(_ checks: CheckList) async {
        let fixture = Fixture(scrambled())
        defer { fixture.watchers.stop() }
        add("Meeting", coding + [(chat, rect(0, 960))], to: fixture)
        let result = await apply("Meeting", fixture)
        checks.expect(result.ok && result.message == "Meeting: 3 of 4 windows in place · 1 skipped: fixture.chat isn’t open",
                      "An app that isn’t open is skipped, and nothing opens it: \(result.message ?? "nothing")")
    }

    private static func sizeLimitAndRefusal(_ checks: CheckList) async {
        let wide = Fixture(scrambled(minimumWidths: [1: 2200]))
        defer { wide.watchers.stop() }
        add("Coding", coding, to: wide)
        let limited = await apply("Coding", wide)
        checks.expect(limited.ok && limited.message?.hasSuffix(" · 1 kept its own size") == true && wide.frame(1).width == 2200,
                      "A window that won’t shrink keeps its size, and the message says so: \(limited.message ?? "nothing")")

        let windows = scrambled(), before = rect(100, 1500), stuck = windows.windows[1]
        let fixture = Fixture(windows, write: { frame, window, crossing in window == stuck ? false : windows.write(frame, window, crossing) })
        defer { fixture.watchers.stop() }
        add("Coding", coding, to: fixture)
        let refused = await apply("Coding", fixture)
        checks.expect(refused.ok && refused.message == "Coding: 2 of 3 windows in place · 1 skipped: fixture.editor wouldn’t move",
                      "A window that refuses to move is skipped: \(refused.message ?? "nothing")")
        checks.expect(fixture.frame(1) == before && fixture.frame(0) == rect(2880, 960) && fixture.frame(2) == rect(1920, 960),
                      "The others still take their places")
        checks.expect(await fixture.undo() && fixture.frame(0) == rect(2700, 900) && fixture.frame(2) == rect(1700, 900),
                      "One Undo puts back the ones that moved")
    }

    private static func automaticTilingTakesTheResult(_ checks: CheckList) async {
        let fixture = Fixture(scrambled())
        defer { fixture.watchers.stop() }
        let old = LearnedSplit(key: SplitKey(display: fixture.key, bundleIDs: [browser, browser, editor]), slots: [], updated: .distantPast)
        fixture.model.settings.learnedSplits = [old]
        add("Coding", coding, to: fixture)
        _ = await apply("Coding", fixture)
        let watcher = fixture.watchers.watchers[fixture.key], placed = frames(fixture)
        checks.expect(watcher?.watches(fixture.windows.visible()) == true, "Automatic tiling follows the new arrangement as it stands")
        checks.expect(fixture.model.settings.learnedSplits == [old], "Applying a layout teaches no split")
        fixture.windows.state.withLock { $0.writes = [] }
        await eventually { watcher?.isBusy == false }
        try? await Task.sleep(for: .seconds(2))
        checks.expect(fixture.windows.state.withLock { $0.writes.isEmpty } && frames(fixture) == placed, "Nothing moves the windows afterwards")
    }

    /// A pair was tiled with a third window floating over it. The layout tiles all three.
    private static func undoGivesBackTheGroup(_ checks: CheckList) async {
        let windows = ClosePriorityFixture([(browser, rect(1000, 900)), (editor, rect(0, 1920)), (chat, rect(1920, 1920))], frontToBack: [0, 1, 2])
        let fixture = Fixture(windows), pair = Array(windows.windows[1...])
        defer { fixture.watchers.stop() }
        let group = windows.visible().filter { pair.contains($0.window) }
        fixture.watchers.watch(group, display: fixture.display)
        add("Three", [(browser, rect(0, 1280)), (editor, rect(1280, 1280)), (chat, rect(2560, 1280))], to: fixture)
        _ = await apply("Three", fixture)
        checks.expect(fixture.watchers.workspaceStore[fixture.origin]?.group.count == 3, "The layout’s windows become the display’s group")
        let undone = await fixture.undo()
        let members = fixture.watchers.workspaceStore[fixture.origin]?.group.map(\.window) ?? []
        checks.expect(undone && Set(members.map(\.windowID)) == Set(pair.map(\.windowID)) && fixture.watchers.watchers[fixture.key]?.watches(group) == true,
                      "Undo gives automatic tiling back the pair it had, without the window floating over it")
    }

    private static func savesAndUpdates(_ checks: CheckList) async {
        let fixture = Fixture(scrambled()), executor = fixture.executor, saved = frames(fixture)
        defer { fixture.watchers.stop() }
        var result = await executor.execute(.saveLayout(name: "  Writing ", replacing: false), source: .menu)
        checks.expect(result.ok && result.message == "Saved Writing · 3 windows" && fixture.model.settings.namedLayouts.map(\.name) == ["Writing"],
                      "Saving keeps the arrangement under its name: \(result.message ?? "nothing")")
        result = await executor.execute(.saveLayout(name: "writing", replacing: false), source: .menu)
        checks.expect(!result.ok && fixture.model.settings.namedLayouts.count == 1, "A name already used is refused")
        _ = await fixture.snap(1, to: rect(0, 1000))
        _ = await apply("Writing", fixture)
        checks.expect(frames(fixture) == saved, "Applying it brings the windows back")
        _ = await fixture.snap(1, to: rect(0, 1000))
        let id = fixture.model.settings.namedLayouts[0].id
        result = await executor.execute(.saveLayout(name: "Writing", replacing: true), source: .menu)
        checks.expect(result.ok && fixture.model.settings.namedLayouts.map(\.id) == [id], "Updating keeps the same layout")
        result = await apply("Writing", fixture)
        checks.expect(result.message == "Writing: everything is already in place" && fixture.frame(1) == rect(0, 1000),
                      "It now holds the new arrangement")
    }

    private static func leavesExcludedAndUnlistedAlone(_ checks: CheckList) async {
        let windows = ClosePriorityFixture([(browser, rect(2700, 900)), (editor, rect(100, 1500)), (chat, rect(1700, 900))], frontToBack: [0, 1, 2])
        let fixture = Fixture(windows, visible: { _, _, excluded, retaining in
            windows.visible(retaining: retaining).filter { !excluded.contains($0.window.bundleID ?? "") }
        })
        defer { fixture.watchers.stop() }
        add("Coding", [(editor, rect(0, 1920)), (browser, rect(1920, 1920))], to: fixture)
        fixture.model.settings.excludedBundleIDs = [browser]
        fixture.model.settings.autoTileExcludedBundleIDs = [editor]
        let result = await apply("Coding", fixture)
        checks.expect(result.message == "Coding: 1 window in place" && fixture.frame(0) == rect(2700, 900),
                      "An app Tessera ignores isn’t moved or counted")
        checks.expect(fixture.frame(1) == rect(0, 1920), "An app that only opted out of automatic tiling still goes to its place")
        checks.expect(fixture.frame(2) == rect(1700, 900), "A window the layout doesn’t mention stays put")
    }

    private static func undoWhileReading(_ checks: CheckList) async {
        let windows = scrambled(), gate = Gate(), before = windows.visible().map(\.frame)
        let fixture = Fixture(windows, visible: { _, _, _, retaining in gate.pass(); return windows.visible(retaining: retaining) })
        defer { fixture.watchers.stop() }
        add("Coding", coding, to: fixture)
        gate.arm()
        let applying = Task { await apply("Coding", fixture) }
        await gate.waitUntilHolding()
        let undo = Task { await fixture.undo() }
        await eventually { fixture.executor.tileScan?.calledOff == true }
        gate.release()
        let result = await applying.value
        _ = await undo.value
        checks.expect(!result.ok && windows.visible().map(\.frame) == before, "Undo while Tessera is still reading windows stops the layout")
    }

    private static func undoWhileMoving(_ checks: CheckList) async {
        let windows = scrambled(), gate = Gate(), slow = windows.windows[2]
        let fixture = Fixture(windows, write: { frame, window, crossing in
            if window == slow { gate.pass() }
            return windows.write(frame, window, crossing)
        })
        defer { fixture.watchers.stop() }
        let before = frames(fixture)
        add("Coding", coding, to: fixture)
        gate.arm()
        let applying = Task { await apply("Coding", fixture) }
        await gate.waitUntilHolding()
        let undo = Task { await fixture.undo() }
        try? await Task.sleep(for: .milliseconds(100))
        gate.release()
        _ = await applying.value
        _ = await undo.value
        await eventually { frames(fixture) == before }
        checks.expect(frames(fixture) == before, "Undo while a slow app is still moving puts every window back")
    }

    private static func displayLeavesWhileReading(_ checks: CheckList) async {
        let windows = scrambled(), gate = Gate(), before = windows.visible().map(\.frame)
        let fixture = Fixture(windows, secondDisplay: true, visible: { _, _, _, retaining in gate.pass(); return windows.visible(retaining: retaining) })
        defer { fixture.watchers.stop() }
        add("Coding", coding, to: fixture)
        gate.arm()
        let applying = Task { await apply("Coding", fixture) }
        await gate.waitUntilHolding()
        fixture.unplugSecond()
        gate.release()
        let result = await applying.value
        checks.expect(!result.ok && windows.visible().map(\.frame) == before, "A display that leaves meanwhile stops the layout before anything moves")
    }

    /// The Undo on What Just Happened?'s card, for a layout that spans two displays.
    private static func undoFromTheCard(_ checks: CheckList) async {
        let fixture = Fixture(scrambled(), secondDisplay: true), before = frames(fixture)
        defer { fixture.watchers.stop() }
        fixture.model.settings.help.autoShow = false
        let help = HelpCenter(model: fixture.model, displays: fixture.displays, executor: fixture.executor,
                              presenter: WindowPresenter(), showHUD: { _ in }, isRingOpen: { false })
        var events: [HelpEvent] = []
        fixture.executor.onEvent = { events.append($0) }
        add("Wide", [(editor, rect(3840, 3840)), (browser, rect(0, 1920)), (browser, rect(1920, 1920))], to: fixture)
        _ = await apply("Wide", fixture)
        guard let event = events.last else { return checks.expect(false, "Applying a layout is recorded") }
        checks.expect(await help.canUndoMove(event), "The card offers Undo after a layout on two displays")
        let result = await CommandBridge.$coachRequest.withValue(.init(event: event, action: .undoMove)) {
            await fixture.executor.execute(.undo, source: .coach)
        }
        checks.expect(result.ok && frames(fixture) == before, "It puts back every window on both")
        _ = await apply("Wide", fixture)
        _ = await fixture.snap(0, to: rect(500, 900))
        checks.expect(await !help.canUndoMove(event), "An older card offers no Undo once something newer has moved")
    }

    private static func whoMayAsk(_ checks: CheckList) async {
        let fixture = Fixture(scrambled()), executor = fixture.executor, before = frames(fixture)
        defer { fixture.watchers.stop() }
        for source in [CommandSource.automation, .hotkey, .ring] {
            let result = await executor.execute(.saveLayout(name: "Sneaky", replacing: false), source: source)
            checks.expect(!result.ok && fixture.model.settings.namedLayouts.isEmpty, "Only Settings can save a layout, not \(source)")
        }
        let restore = await executor.execute(.restoreDesk, source: .automation)
        checks.expect(!restore.ok && frames(fixture) == before, "Automation can’t restore the desk")
        let missing = await apply("Nowhere", fixture, source: .automation)
        checks.expect(missing.message == "No layout named “Nowhere”", "A layout that isn’t there is named in the failure")
        add("Coding", coding, to: fixture)
        checks.expect(await apply("Coding", fixture, source: .automation).ok, "Automation can apply a layout, as it can run a cycle")
    }
}
