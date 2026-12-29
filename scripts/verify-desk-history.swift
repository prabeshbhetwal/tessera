import AppKit
import os
import TesseraCore

/// Restore My Desk's short history, and which moves count as the person's own (PRO-203).
@MainActor
enum VerifyDeskHistory {
    typealias Desk = VerifyDeskRecorder.Desk
    static let rect = ExecutorFixture.rect
    static let mess = VerifyDeskRecorder.mess
    static func frames(_ desk: Desk) -> [CGRect] { VerifyDeskRecorder.frames(desk).map(\.integralRounded) }

    static func run() async throws {
        let checks = CheckList()
        await goesBackOneFurther(checks)
        await startsAgain(checks)
        await anyOtherMoveStartsAgain(checks)
        await aRefusalGetsOneMoreTry(checks)
        await wakingIsNotTheirMove(checks)
        await aTwinElsewhere(checks)
        await waitsForUnlock(checks)
        await dragsAreNoticed(checks)
        await presses(checks)
        try checks.finish()
    }

    /// Three settled arrangements, and a mess on screen that hasn't settled. Newest first.
    static func messyAfternoon(refusing: OSAllocatedUnfairLock<Bool>? = nil) async -> (desk: Desk, settled: [[CGRect]]) {
        let windows = VerifyLayouts.scrambled(), editor = windows.windows[1]
        // The editor's app says yes and leaves its window alone.
        let write: ExecutorFixture.Write = { frame, window, crossing in
            if window == editor, refusing?.withLock({ $0 }) == true { return true }
            return windows.write(frame, window, crossing)
        }
        let desk = Desk(ExecutorFixture(windows, write: write))
        await desk.settle()
        var settled = [frames(desk)]
        for (index, goal) in [(1, rect(0, 1000)), (0, rect(2000, 1800))] {
            _ = await desk.fixture.snap(index, to: goal)
            desk.recorder.activity()
            await desk.settle()
            settled.insert(frames(desk), at: 0)
        }
        mess(desk.fixture)
        return (desk, settled)
    }

    private static func goesBackOneFurther(_ checks: CheckList) async {
        let (desk, settled) = await messyAfternoon(), before = desk.history, messy = frames(desk)
        defer { desk.stop() }
        checks.expect(before.count == 3, "Each arrangement that really differs is kept, newest first")
        let first = await desk.restore()
        checks.expect(first.ok && frames(desk) == settled[0] && first.message == "Desk from \(DeskTime.text(before[0].updated)): 3 windows back in place",
                      "The newest one that differs from the screen comes back, and says when it’s from: \(first.message ?? "nothing")")
        desk.recorder.activity()
        await desk.settle()
        checks.expect(desk.history == before, "A restored desk that settles changes nothing in the history")
        _ = await desk.restore()
        checks.expect(frames(desk) == settled[1], "Pressed again, it goes back one further")
        checks.expect(await desk.fixture.undo() && frames(desk) == settled[0], "Undo returns to where things were before that press")
        _ = await desk.restore()
        checks.expect(frames(desk) == settled[1], "The press after Undo goes to the same one again")
        _ = await desk.restore()
        checks.expect(frames(desk) == settled[2], "Then to the oldest")
        desk.recorder.activity()
        await desk.settle()
        let last = await desk.restore()
        checks.expect(last.ok && frames(desk) == settled[2] && last.message?.hasPrefix("Already at the oldest desk Tessera remembers") == true,
                      "At the oldest it says so and moves nothing: \(last.message ?? "nothing")")
        checks.expect(desk.history == before, "Going back never shuffles or overwrites the history")
        for _ in 0..<3 { _ = await desk.fixture.undo() }
        checks.expect(frames(desk) == messy, "Undo goes all the way back to the mess, one press at a time")
    }

    private static func startsAgain(_ checks: CheckList) async {
        let (desk, settled) = await messyAfternoon(), fixture = desk.fixture
        defer { desk.stop() }
        // Ten minutes pass at once here, so nothing may settle between two presses.
        desk.away.on = true
        _ = await desk.restore()
        _ = await desk.restore()
        desk.drag(0)
        _ = await desk.restore()
        checks.expect(frames(desk) == settled[0], "Once the person has moved a window, it starts from the newest again")
        _ = await desk.restore()
        _ = await fixture.executor.execute(.applyLayout(name: "None"), source: .menu)
        checks.expect(desk.position != nil, "A command that moves nothing doesn’t start it again")
        _ = await fixture.snap(1, to: rect(700, 900))
        _ = await desk.restore()
        checks.expect(frames(desk) == settled[0], "So does a window moved with a Tessera command")
        _ = await desk.restore()
        desk.recorder.displaysChanged()
        checks.expect(desk.position == nil, "So does a display change or a wake")
    }

    /// Automatic tiling and Undo move windows without a command that says so.
    private static func anyOtherMoveStartsAgain(_ checks: CheckList) async {
        let (desk, settled) = await messyAfternoon(), fixture = desk.fixture, before = desk.history
        defer { desk.stop() }
        _ = await desk.restore()
        _ = await desk.restore()
        // As a join or a fill does: straight to the window service, here in work a restore started that outlives it.
        let window = fixture.windows.windows[1], service = fixture.service, goal = rect(700, 900)
        let tiling = await fixture.executor.notingPlaced(by: .restoreDesk) {
            Task {
                try? await Task.sleep(for: .milliseconds(50))
                _ = await service.moveTogether([(window, goal)], primaryHeight: 1000, duration: 0)
            }
        }
        await tiling.value
        checks.expect(desk.position == nil, "A window moved by automatic tiling starts it again")
        desk.recorder.activity()
        await desk.settle()
        checks.expect(desk.history.count == before.count + 1, "And the arrangement it leaves is remembered once it settles")
        mess(fixture)
        let newest = desk.history[0]
        _ = await desk.restore()
        checks.expect(desk.position?.id == newest.id && frames(desk)[1] == rect(700, 900), "The next press goes to the newest")
        _ = await desk.restore()
        checks.expect(frames(desk) == settled[0] && desk.position != nil, "Restore’s own moves don’t start it again")
        checks.expect(await fixture.undo() && desk.position == nil, "Undo does")
    }

    private static func aRefusalGetsOneMoreTry(_ checks: CheckList) async {
        let refusing = OSAllocatedUnfairLock(initialState: false), (desk, settled) = await messyAfternoon(refusing: refusing), fixture = desk.fixture
        defer { desk.stop() }
        desk.away.on = true
        let messy = frames(desk)[1]
        refusing.withLock { $0 = true }
        let first = await desk.restore()
        checks.expect(frames(desk)[0] == settled[0][0] && frames(desk)[1] == messy, "The other windows go back without the one that refuses: \(first.message ?? "nothing")")
        refusing.withLock { $0 = false }
        _ = await desk.restore()
        checks.expect(frames(desk) == settled[0], "The next press tries the same desk again for a window that refused")
        _ = await desk.restore()
        checks.expect(frames(desk) == settled[1], "Once it has gone, the next press goes further back")
        mess(fixture)
        desk.recorder.displaysChanged()
        refusing.withLock { $0 = true }
        var went: [String?] = []
        for _ in 0..<7 {
            _ = await desk.restore()
            went.append(desk.position?.id)
        }
        let ids = desk.history.map(\.id)
        checks.expect(went == [ids[0], ids[0], ids[1], ids[1], ids[2], ids[2], ids[2]], "A window that always refuses gets one more try at each desk and never stops it going back")
        checks.expect(await desk.restore().message?.hasPrefix("No desk older than the one from ") == true,
                      "Then it says there is no older one, not that it got there")
    }

    private static func wakingIsNotTheirMove(_ checks: CheckList) async {
        let desk = Desk(ExecutorFixture(VerifyLayouts.scrambled())), fixture = desk.fixture
        defer { desk.stop() }
        await desk.settle()
        let before = desk.history
        // The Mac wakes with the same displays and the windows somewhere else. An app then moves its window once more.
        desk.recorder.displaysChanged()
        mess(fixture)
        await desk.settle()
        mess(fixture)
        desk.recorder.activity()
        await desk.settle()
        checks.expect(desk.history == before && !before.isEmpty, "Where windows end up after a wake isn’t taken for the person’s desk")
        desk.drag(0, 1, 2)
        mess(fixture)
        await desk.settle()
        checks.expect(desk.history == before, "Nor is where an app moves a window after the person has")
        desk.drag(0, 1, 2)
        await desk.settle()
        checks.expect(desk.history.count == 2, "Once the person has moved them, it is")
    }

    /// After a restart, an app has one window here and another on a different desktop.
    private static func aTwinElsewhere(_ checks: CheckList) async {
        let apps = [(VerifyLayouts.browser, rect(0, 900)), (VerifyLayouts.editor, rect(1800, 1500))]
        let first = Desk(ExecutorFixture(ClosePriorityFixture(apps, frontToBack: [0, 1])))
        await first.settle()
        first.stop()
        for isTab in [false, true] {
            let windows = ClosePriorityFixture([(VerifyLayouts.browser, rect(500, 700)), (VerifyLayouts.editor, rect(1900, 1200)),
                                                (VerifyLayouts.browser, rect(0, 900))], frontToBack: [0, 1], sharesApp: true)
            windows.state.withLock { $0.removed[windows.windows[2].windowID!] = true }
            let desk = Desk(ExecutorFixture(windows), file: first.file, session: "after a restart")
            defer { desk.stop() }
            await desk.load()
            if isTab { desk.fixture.tabs.withLock { $0 = [windows.windows[2].windowID!] } }
            let result = await desk.restore()
            checks.expect((desk.fixture.frame(0) == rect(0, 900)) == isTab, isTab
                ? "A background tab doesn’t count as another window"
                : "An app’s only window here isn’t taken for the remembered one while another is on a different desktop: \(result.message ?? "nothing")")
        }
    }

    private static func waitsForUnlock(_ checks: CheckList) async {
        let desk = Desk(ExecutorFixture(VerifyLayouts.scrambled()))
        defer { desk.stop() }
        desk.away.on = true
        await desk.load()
        await desk.settle()
        for _ in 0..<20 { await Task.yield() }
        checks.expect(desk.waits == 1 && desk.recorder.isIdle && desk.history.isEmpty, "Locked, it looks once and doesn’t keep trying: \(desk.waits)")
        desk.away.on = false
        desk.recorder.returned()
        await desk.settle()
        checks.expect(desk.remembered?.windows.count == 3, "Unlocking resumes it")
    }

    private static func dragsAreNoticed(_ checks: CheckList) async {
        let fixture = ExecutorFixture(VerifyLayouts.scrambled()), windows = fixture.windows, target = windows.windows[1]
        defer { fixture.watchers.stop() }
        var moved: [CGWindowID] = [], ended = CGRect.null, reads = 0
        let watch = WindowDragWatch(read: {
            await MainActor.run { reads += 1 }
            return await fixture.service.windowsInFront()
        }, onMoved: {
            moved.append($0.windowID)
            ended = $1
        })
        let start = windows.read(target)!, title = CGPoint(x: start.minX + 40, y: start.minY + 10)
        // The first read has to finish before the window is somewhere else, as it does in a real drag.
        func drag(by offset: CGFloat) async {
            let before = reads
            watch.pressed(at: title)
            watch.dragged()
            await eventually { reads > before }
            try? await Task.sleep(for: .milliseconds(30))
            for _ in 0..<10 { watch.dragged() }
            windows.state.withLock { $0.frames[target.windowID!] = start.offsetBy(dx: offset, dy: 0) }
            watch.released()
            await eventually { reads > before + 1 }
            try? await Task.sleep(for: .milliseconds(30))
        }
        watch.pressed(at: title)
        watch.released()
        checks.expect(reads == 0, "A click asks nothing")
        await drag(by: 0)
        checks.expect(moved.isEmpty && reads == 2, "Dragging inside a window, such as selecting text, isn’t a move, and costs two questions")
        await drag(by: 300)
        checks.expect(moved == [target.windowID!] && ended == start.offsetBy(dx: 300, dy: 0), "A window dragged within the same app is noticed")
        // A window that moves by itself while the person drags elsewhere.
        watch.pressed(at: CGPoint(x: 3800, y: 20))
        watch.dragged()
        await eventually { reads == 5 }
        try? await Task.sleep(for: .milliseconds(30))
        windows.state.withLock { $0.frames[target.windowID!] = start }
        watch.released()
        await eventually { reads == 6 }
        try? await Task.sleep(for: .milliseconds(30))
        checks.expect(moved.count == 1, "A window that moves by itself during a drag elsewhere isn’t the person’s move")
    }
}

private extension CGRect {
    /// Places are stored as shares of the display, so a frame can come back a rounding error away.
    var integralRounded: CGRect { CGRect(x: minX.rounded(), y: minY.rounded(), width: width.rounded(), height: height.rounded()) }
}
