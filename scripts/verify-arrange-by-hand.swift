import AppKit
import os
import TesseraCore

/// Named layouts and Restore My Desk around the person's own moves, refused moves and other Spaces (PRO-203).
@MainActor
enum VerifyArrangeByHand {
    private typealias Fixture = ExecutorFixture
    private static let rect = Fixture.rect
    private static let browser = VerifyLayouts.browser, editor = VerifyLayouts.editor, chat = VerifyLayouts.chat

    static func run() async throws {
        let checks = CheckList()
        await aHeldWindowStays(checks)
        await aQuickDragWins(checks)
        await refusedKeepsTheGroup(checks)
        await countsOnlyWhatMoved(checks)
        await cardAfterSwitchingSpaces(checks)
        await excludedAppsStillCount(checks)
        await dropsAndDesks(checks)
        try checks.finish()
    }

    private static let coding = [(editor, rect(0, 1920)), (browser, rect(1920, 960)), (browser, rect(2880, 960))]
    private static func apply(_ name: String, _ fixture: ExecutorFixture) async -> CommandResult {
        await fixture.executor.execute(.applyLayout(name: name), source: .menu)
    }
    private static func put(_ frame: CGRect, _ index: Int, in windows: ClosePriorityFixture) {
        windows.state.withLock { $0.frames[windows.windows[index].windowID!] = CoordinateSpace.toAX(frame, primaryHeight: 1000) }
    }

    /// The button goes down before the layout is applied and comes up with the editor somewhere new.
    private static func aHeldWindowStays(_ checks: CheckList) async {
        let fixture = Fixture(VerifyLayouts.scrambled()), held = VerifyDeskRecorder.Flag()
        defer { fixture.watchers.stop() }
        VerifyLayouts.add("Coding", coding, to: fixture)
        held.on = true
        fixture.watchers.mouseDown = { held.on }
        let applying = Task { await apply("Coding", fixture) }
        try? await Task.sleep(for: .milliseconds(400))
        checks.expect(fixture.windows.state.withLock { $0.writes.isEmpty }, "Nothing moves while a mouse button is held")
        put(rect(500, 1500), 1, in: fixture.windows)
        held.on = false
        let result = await applying.value
        checks.expect(fixture.frame(1) == rect(500, 1500), "A window dragged meanwhile stays where the person put it")
        checks.expect(result.message == "Coding: 2 of 3 windows in place · 1 skipped: fixture.editor was being moved"
            && fixture.frame(0) == rect(2880, 960) && fixture.frame(2) == rect(1920, 960), "The others still go: \(result.message ?? "nothing")")
    }

    /// Dragged and let go between the read and the move.
    private static func aQuickDragWins(_ checks: CheckList) async {
        let windows = VerifyLayouts.scrambled()
        let fixture = Fixture(windows, visible: { _, _, _, retaining in
            let seen = windows.visible(retaining: retaining)
            windows.state.withLock { $0.frames[windows.windows[1].windowID!] = CoordinateSpace.toAX(CGRect(x: 500, y: 0, width: 1500, height: 1000), primaryHeight: 1000) }
            return seen
        })
        defer { fixture.watchers.stop() }
        VerifyLayouts.add("Coding", coding, to: fixture)
        let result = await apply("Coding", fixture)
        checks.expect(fixture.frame(1) == rect(500, 1500) && result.message?.contains("was being moved") == true,
                      "A quick drag while Tessera was reading wins too: \(result.message ?? "nothing")")
    }

    /// A tiled pair with a third window minimised out of it.
    private static func refusedKeepsTheGroup(_ checks: CheckList) async {
        for refuses in [true, false] {
            let windows = ClosePriorityFixture([(browser, rect(0, 1280)), (editor, rect(1280, 1280)), (chat, rect(2560, 1280))], frontToBack: [0, 1, 2])
            let fixture = Fixture(windows, write: { frame, window, crossing in refuses ? false : windows.write(frame, window, crossing) })
            defer { fixture.watchers.stop() }
            let watchers = fixture.watchers, minimised = windows.windows[2], pair = Array(windows.windows[..<2])
            watchers.watch(windows.visible(), display: fixture.display)
            await watchers.reserveMembers([minimised], on: fixture.key, minimised: true)
            windows.state.withLock { state in
                state.frontToBack.removeAll { $0 == minimised }
                state.removed[minimised.windowID!] = true
            }
            func isWhole() -> Bool {
                let record = watchers.workspaceStore[fixture.origin]
                return record?.group.map(\.window) == pair && record?.reserved.map(\.window) == [minimised]
                    && watchers.minimisedWindows.isWatching(minimised)
                    && watchers.watchers[fixture.key]?.watches(windows.visible()) == true
            }
            watchers.watch(windows.visible(), display: fixture.display)
            guard isWhole() else { checks.expect(false, "The check has a group with a window minimised out of it"); continue }
            VerifyLayouts.add("Swapped", [(editor, rect(0, 1000)), (browser, rect(1000, 2840))], to: fixture)
            let result = await apply("Swapped", fixture)
            if refuses {
                checks.expect(!result.ok && result.message?.hasPrefix("Swapped: nothing moved") == true,
                              "When every window refuses, it says nothing moved: \(result.message ?? "nothing")")
                checks.expect(isWhole(), "The tiled group, its minimised window’s place and both watches stay as they were")
            } else {
                checks.expect(result.ok && !watchers.minimisedWindows.isWatching(minimised), "A layout that moves them lets the old group go")
                checks.expect(await fixture.undo() && isWhole(), "Undo brings back the group, the place kept for the minimised window, and both watches")
            }
        }
    }

    private static func countsOnlyWhatMoved(_ checks: CheckList) async {
        // The app says yes and leaves its window as it is: somewhere else, or in the right corner and too wide.
        for from in [rect(100, 1500), rect(0, 2100)] {
            let windows = VerifyLayouts.scrambled(), stuck = windows.windows[1]
            put(from, 1, in: windows)
            let fixture = Fixture(windows, write: { frame, window, crossing in window == stuck ? true : windows.write(frame, window, crossing) })
            defer { fixture.watchers.stop() }
            VerifyLayouts.add("Coding", coding, to: fixture)
            let result = await apply("Coding", fixture)
            checks.expect(result.message == "Coding: 2 of 3 windows in place · 1 skipped: fixture.editor wouldn’t move",
                          "A window whose frame didn’t change isn’t counted as moved: \(result.message ?? "nothing")")
        }
    }

    private static func cardAfterSwitchingSpaces(_ checks: CheckList) async {
        let fixture = Fixture(VerifyLayouts.scrambled()), before = VerifyLayouts.frames(fixture)
        defer { fixture.watchers.stop() }
        fixture.model.settings.help.autoShow = false
        let help = HelpCenter(model: fixture.model, displays: fixture.displays, executor: fixture.executor,
                              presenter: WindowPresenter(), showHUD: { _ in }, isRingOpen: { false })
        var events: [HelpEvent] = []
        fixture.executor.onEvent = { events.append($0) }
        VerifyLayouts.add("Coding", coding, to: fixture)
        _ = await apply("Coding", fixture)
        guard let event = events.last else { return checks.expect(false, "Applying a layout is recorded") }
        let placed = VerifyLayouts.frames(fixture)
        func undoFromCard() async -> CommandResult {
            await CommandBridge.$coachRequest.withValue(.init(event: event, action: .undoMove)) {
                await fixture.executor.execute(.undo, source: .coach)
            }
        }
        fixture.space.withLock { $0 = 2 }
        checks.expect(await !help.canUndoMove(event), "After switching Spaces the card offers no Undo, like any other card")
        let refused = await undoFromCard()
        checks.expect(!refused.ok && VerifyLayouts.frames(fixture) == placed, "And its Undo moves nothing")
        fixture.space.withLock { $0 = 1 }
        checks.expect(await help.canUndoMove(event), "Back on that Space it offers Undo again")
        let undone = await undoFromCard()
        checks.expect(undone.ok && VerifyLayouts.frames(fixture) == before, "And it works")
    }

    /// The editor's place is on a display that isn't connected, and its app is excluded.
    private static func excludedAppsStillCount(_ checks: CheckList) async {
        let fixture = Fixture(VerifyLayouts.scrambled(), secondDisplay: true)
        defer { fixture.watchers.stop() }
        VerifyLayouts.add("Wide", [(browser, rect(0, 1920)), (editor, rect(3840, 3840))], to: fixture)
        fixture.model.settings.excludedBundleIDs = [editor]
        fixture.unplugSecond()
        let before = VerifyLayouts.frames(fixture), result = await apply("Wide", fixture)
        let onMain = [fixture.frame(0), fixture.frame(2)].filter { $0 == rect(0, 1920) }.count
        checks.expect(onMain == 1 && fixture.frame(1) == before[1], "Leaving out an excluded app keeps the layout’s other places on their own display: \(result.message ?? "nothing")")
    }

    /// Drag to snap and Swap finish through a command of their own.
    private static func dropsAndDesks(_ checks: CheckList) async {
        let fixture = Fixture(VerifyLayouts.scrambled()), executor = fixture.executor, window = fixture.windows.windows[1]
        defer { fixture.watchers.stop() }
        var placed = Set<CGWindowID>()
        executor.onPlaced = { placed.formUnion($0.keys.map(\.windowID)) }
        func drop() -> WindowDrop {
            let before = fixture.frame(1)
            let plan = DragPlan(window: window, before: before, ticket: fixture.service.mutationContext.capture(), surroundings: SnapSurroundings(current: before))
            return WindowDrop(plan: plan, goal: .snap(.init(action: .leftHalf, display: fixture.key, isShared: false)), point: .zero, gate: DropGate())
        }
        VerifyLayouts.add("Coding", coding, to: fixture)
        executor.holdForDrop(drop())
        let result = await apply("Coding", fixture)
        checks.expect(result.message == "Coding: 3 windows in place" && executor.windowDrop == nil && fixture.watchers.ownMoves == 0,
                      "A layout asked for just after a drop takes its place: \(result.message ?? "nothing")")
        put(rect(900, 1500), 1, in: fixture.windows)
        placed = []
        fixture.model.restoredDesk = RestoredDesk(id: "one", triesAgain: false, moves: fixture.service.moves.value)
        let snap = drop()
        executor.holdForDrop(snap)
        let finished = await executor.execute(.finishDrag(token: snap.token), source: .hand)
        checks.expect(finished.ok && placed.contains(window.windowID!) && fixture.model.restoredDesk(fixture.service.moves) == nil,
                      "A window snapped by dragging counts as the person’s own move: \(finished.message ?? "ok")")
    }
}
