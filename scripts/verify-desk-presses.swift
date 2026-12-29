import AppKit
import os
import TesseraCore

/// Restore My Desk pressed before Tessera has heard about a drag, and what a Redo leaves behind after a wake (PRO-212).
@MainActor
extension VerifyDeskHistory {
    static func presses(_ checks: CheckList) async {
        await rightAfterADrag(checks)
        await aLateArrivalIsNotADrag(checks)
        await aRedoThatStopsHalfway(checks)
    }

    /// The window is somewhere else and nobody has said so: `WindowDragWatch` is still waiting, or missed it.
    private static func slip(_ index: Int, in desk: Desk, to frame: CGRect) {
        let windows = desk.fixture.windows
        windows.state.withLock { $0.frames[windows.windows[index].windowID!] = CoordinateSpace.toAX(frame, primaryHeight: 1000) }
    }

    private static func rightAfterADrag(_ checks: CheckList) async {
        let refusing = OSAllocatedUnfairLock(initialState: false), (desk, settled) = await messyAfternoon(refusing: refusing)
        defer { desk.stop() }
        desk.away.on = true
        _ = await desk.restore()
        _ = await desk.restore()
        let second = frames(desk)
        slip(0, in: desk, to: rect(300, 700))
        _ = await desk.restore()
        checks.expect(second == settled[1] && frames(desk) == settled[0], "Pressed right after a drag, it starts from the newest again")

        mess(desk.fixture)
        desk.recorder.displaysChanged()
        refusing.withLock { $0 = true }
        var went: [String?] = []
        for press in 0..<4 {
            if press == 1 { slip(0, in: desk, to: rect(300, 700)) }
            _ = await desk.restore()
            went.append(desk.position?.id)
        }
        let ids = desk.history.map(\.id)
        checks.expect(went == [ids[0], ids[0], ids[0], ids[1]], "A window that refuses then still gets its one more try, and no more")
    }

    /// The app says no, and moves its window a moment after Tessera has looked.
    private static func aLateArrivalIsNotADrag(_ checks: CheckList) async {
        let refusing = OSAllocatedUnfairLock(initialState: false), (desk, settled) = await messyAfternoon(refusing: refusing)
        defer { desk.stop() }
        desk.away.on = true
        _ = await desk.restore()
        _ = await desk.restore()
        refusing.withLock { $0 = true }
        _ = await desk.restore()
        let waiting = desk.position, stayed = frames(desk)[1] == settled[1][1]
        slip(1, in: desk, to: settled[2][1])
        refusing.withLock { $0 = false }
        let last = await desk.restore()
        checks.expect(waiting?.id == desk.history[2].id && waiting?.triesAgain == true && stayed && frames(desk) == settled[2]
                          && last.message?.hasPrefix("Already at the oldest desk") == true, "A window that gets to its place late isn’t taken for a drag")
    }

    /// The Mac wakes between an Undo and its Redo. Only where a Redo really put a window is the person's desk.
    private static func aRedoThatStopsHalfway(_ checks: CheckList) async {
        for stopsHalfway in [true, false] {
            let windows = VerifyLayouts.scrambled(), editor = windows.windows[1], stops = OSAllocatedUnfairLock(initialState: false)
            let desk = Desk(ExecutorFixture(windows, write: { frame, window, crossing in
                guard window == editor, stops.withLock({ $0 }), let now = windows.read(window) else { return windows.write(frame, window, crossing) }
                return windows.write(CGRect(origin: now.origin, size: frame.size), window, crossing)
            }))
            defer { desk.stop() }
            await desk.settle()
            let before = desk.history, home = frames(desk)
            // On its own, so the other windows stay where they are.
            _ = await desk.fixture.service.apply(rect(0, 1000), to: editor, primaryHeight: 1000, crossingDisplays: false)
            _ = await desk.fixture.undo()
            desk.recorder.displaysChanged()
            await desk.settle()
            stops.withLock { $0 = stopsHalfway }
            let redone = await desk.fixture.executor.execute(.redo, source: .hotkey)
            desk.recorder.activity()
            await desk.settle()
            if stopsHalfway {
                checks.expect(!redone.ok && frames(desk) != home && desk.history == before && before.count == 1,
                              "After a wake, a place where an app stopped a Redo halfway isn’t remembered")
            } else {
                checks.expect(redone.ok && desk.history.count == 2, "The place a Redo really put it is")
            }
        }
    }
}
