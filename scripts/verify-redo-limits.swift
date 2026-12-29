import AppKit
import os
import TesseraCore

/// What stops or bends a Redo: refusals, closed windows, excluded apps, other Spaces, unplugged displays, quick presses.
@MainActor
extension VerifyRedo {
    static func limits(_ checks: CheckList) async {
        await closedWindows(checks)
        await refusedSizes(checks)
        await refusedByOne(checks)
        await excludedApps(checks)
        await anotherSpace(checks)
        await unpluggedDisplay(checks)
        await quickPresses(checks)
        await aSnapDuringRedo(checks)
        await aSnapDuringUndo(checks)
        await aHeldButton(checks)
        await pendingWork(checks)
    }

    private static func closedWindows(_ checks: CheckList) async {
        let f = pair()
        defer { f.watchers.stop() }
        _ = await f.snap(0, to: Fixture.rect(0, 1280))
        _ = await f.undo()
        f.windows.remove(1)
        let redone = await redo(f)
        checks.expect(redone.ok && f.frame(0) == Fixture.rect(0, 1280), "Redo moves the window that is still open")

        // Closed windows answer nothing, and take no frame.
        let closed = OSAllocatedUnfairLock(initialState: false)
        let gone = pair(read: { windows in { window in closed.withLock { $0 } ? nil : windows.read(window) } },
                        write: { windows in { frame, window, crossing in
                            closed.withLock { $0 } ? false : windows.write(frame, window, crossing)
                        } })
        defer { gone.watchers.stop() }
        _ = await gone.snap(0, to: Fixture.rect(0, 1280))
        _ = await gone.undo()
        gone.windows.remove(0)
        gone.windows.remove(1)
        closed.withLock { $0 = true }
        let nothing = await redo(gone)
        checks.expect(!nothing.ok && nothing.message == "Nothing to redo", "With every window closed there is nothing to redo")
    }

    private static func refusedSizes(_ checks: CheckList) async {
        let refusing = OSAllocatedUnfairLock(initialState: false)
        let f = pair(write: { windows in { frame, window, crossing in
            refusing.withLock { $0 } ? false : windows.write(frame, window, crossing)
        } })
        defer { f.watchers.stop() }
        var kinds: [HelpEventKind] = []
        f.executor.onEvent = { kinds.append($0.kind) }
        _ = await f.snap(0, to: Fixture.rect(0, 1280))
        let snapped = frames(f), learned = f.saved([0, 1])
        _ = await f.undo()
        refusing.withLock { $0 = true }
        let refused = await redo(f)
        let isExplained = if case .stopped(.redo, .failed) = kinds.last { true } else { false }
        checks.expect(!refused.ok && refused.message?.hasPrefix("Couldn’t redo the move for ") == true
                          && isExplained && frames(f) == halves && f.saved([0, 1]) == nil,
                      "A Redo the apps refuse says so and changes nothing")
        refusing.withLock { $0 = false }
        let retried = await redo(f)
        checks.expect(retried.ok && frames(f) == snapped && f.saved([0, 1]) == learned, "It can be tried again, split included")
    }

    /// The first window goes; the second keeps its size, and stays for another Redo.
    private static func refusedByOne(_ checks: CheckList) async {
        let refusing = OSAllocatedUnfairLock(initialState: false)
        let f = pair(write: { windows in { frame, window, crossing in
            window == windows.windows[1] && refusing.withLock { $0 } ? false : windows.write(frame, window, crossing)
        } })
        defer { f.watchers.stop() }
        _ = await f.snap(0, to: Fixture.rect(0, 1280))
        let snapped = frames(f), learned = f.saved([0, 1])
        let widths = { f.watchers.workspaceStore[f.origin]?.group.map { Int($0.frame.width) } }
        _ = await f.undo()
        refusing.withLock { $0 = true }
        let partly = await redo(f)
        checks.expect(partly.ok && partly.message?.hasPrefix("Redone · ") == true && partly.message?.hasSuffix(" isn’t back in place") == true
                          && f.frame(0) == snapped[0] && f.frame(1) == halves[1], "A partial Redo names the window that stayed")
        refusing.withLock { $0 = false }
        let rest = await redo(f)
        checks.expect(rest.ok && frames(f) == snapped, "Another Redo moves the one that stayed")
        checks.expect(widths() == [1280, 2560] && learned != nil && f.saved([0, 1]) == learned, "With the group and split of the whole step")
        _ = await f.undo()
        checks.expect(frames(f) == halves && widths() == [1920, 1920] && f.saved([0, 1]) == nil, "One Undo takes both parts back, with the group and split")
        _ = await redo(f)
        checks.expect(frames(f) == snapped && f.saved([0, 1]) == learned, "And one Redo brings back all of it")
    }

    private static func excludedApps(_ checks: CheckList) async {
        let f = pair()
        defer { f.watchers.stop() }
        _ = await f.snap(0, to: Fixture.rect(0, 1280))
        _ = await f.undo()
        f.model.settings.excludedBundleIDs = ["fixture.b"]
        VerifySnapFollowing.set(f, 1, to: Fixture.rect(2000, 1800))
        let one = await redo(f)
        checks.expect(one.ok && f.frame(0).width == 1280 && f.frame(1) == Fixture.rect(2000, 1800),
                      "Redo leaves an app excluded since alone, wherever its window is")
        _ = await f.undo()
        f.model.settings.excludedBundleIDs = ["fixture.a", "fixture.b"]
        let none = await redo(f)
        checks.expect(!none.ok && none.message == "Nothing to redo" && f.frame(0) == halves[0], "With every app excluded there is nothing to redo")
    }

    private static func anotherSpace(_ checks: CheckList) async {
        let f = pair()
        defer { f.watchers.stop() }
        _ = await f.snap(0, to: Fixture.rect(0, 1280))
        let learned = f.saved([0, 1]), first = f.origin
        let group = { f.watchers.workspaceStore[first]?.group.map { Int($0.frame.width) } }
        await eventually { group()?.isEmpty == false }
        // Adjusted by hand since: only the watch knows.
        let windows = f.windows.windows
        VerifySnapFollowing.set(f, 0, to: Fixture.rect(0, 1400))
        VerifySnapFollowing.set(f, 1, to: Fixture.rect(1400, 2440))
        let adjusted = frames(f)
        f.watchers.watchers[f.key]?.baseline = windows.indices.map { (windows[$0], f.frame($0)) }
        _ = await f.undo()
        f.space.withLock { $0 = 2 }
        // As macOS says it.
        f.watchers.contextsChanged(spaceNotification: true)
        let second = f.origin, before = f.watchers.workspaceStore[second]?.group.count
        let redone = await redo(f)
        checks.expect(first != second && redone.ok && frames(f) == adjusted && f.saved([0, 1]) == learned,
                      "Redo from another Space brings back the windows and their split, as Undo does")
        checks.expect(group() == [1400, 2440] && f.watchers.workspaceStore[second]?.group.count == before,
                      "The group goes back to its own Space, not the one in front")
        _ = await f.undo()
        checks.expect(group() == [1920, 1920] && f.watchers.workspaceStore[second]?.group.count == before,
                      "And Undo gives that Space its earlier group back")
    }

    private static func unpluggedDisplay(_ checks: CheckList) async {
        let f = pair([Fixture.rect(0, 1920), Fixture.rect(3840, 1920)], secondDisplay: true)
        defer { f.watchers.stop() }
        _ = await f.service.apply(Fixture.rect(4800, 960), to: f.windows.windows[1], primaryHeight: 1000, crossingDisplays: false)
        _ = await f.undo()
        f.unplugSecond()
        // macOS brings its windows to the display that is left.
        VerifySnapFollowing.set(f, 1, to: Fixture.rect(500, 1920))
        let refused = await redo(f)
        checks.expect(!refused.ok && refused.message == "Nothing to redo" && f.frame(1) == Fixture.rect(500, 1920),
                      "A window macOS moved off an unplugged display stays where it is")

        let g = pair([Fixture.rect(0, 1920), Fixture.rect(960, 1920)], secondDisplay: true)
        defer { g.watchers.stop() }
        _ = await g.service.apply(Fixture.rect(4800, 1920), to: g.windows.windows[1], primaryHeight: 1000, crossingDisplays: true)
        _ = await g.undo()
        g.unplugSecond()
        let moved = await redo(g)
        checks.expect(moved.ok && g.frame(1).intersects(ClosePriorityFixture.usable),
                      "A Redo to a display that has gone puts the window within reach")
    }

    private static func quickPresses(_ checks: CheckList) async {
        let gate = Gate()
        let f = pair(write: { windows in { frame, window, crossing in
            if window == windows.windows[1] { gate.pass() }
            return windows.write(frame, window, crossing)
        } })
        defer { f.watchers.stop() }
        var states = [frames(f)]
        for width: CGFloat in [1280, 2560, 960] {
            _ = await f.snap(0, to: Fixture.rect(0, width))
            states.append(frames(f))
        }
        for _ in 0..<3 { _ = await f.undo() }
        gate.arm()
        let first = Task { await redo(f) }
        await gate.waitUntilHolding()
        let rest = [Task { await redo(f) }, Task { await redo(f) }]
        await eventually { f.executor.undoWaiters.count == 2 }
        let couldStill = await f.executor.canRedo()
        gate.release()
        let ok = await first.value.ok
        var all = ok
        for task in rest { all = await task.value.ok && all }
        checks.expect(couldStill && all && frames(f) == states[3], "Three quick presses redo three steps")

        _ = await f.undo()
        gate.arm()
        let redoing = Task { await redo(f) }
        await gate.waitUntilHolding()
        let undoing = Task { await f.undo() }
        await eventually { !f.executor.undoWaiters.isEmpty }
        gate.release()
        let redone = await redoing.value.ok, undone = await undoing.value
        checks.expect(redone && undone && frames(f) == states[2], "An Undo pressed while Redo is moving windows takes that Redo back")

        gate.arm()
        let undo = Task { await f.undo() }
        await gate.waitUntilHolding()
        let again = Task { await redo(f) }
        await eventually { !f.executor.undoWaiters.isEmpty }
        gate.release()
        _ = await undo.value
        let answer = await again.value
        checks.expect(answer.ok && frames(f) == states[2], "A Redo pressed while Undo is moving windows puts that step back")

        gate.arm()
        let one = Task { await f.undo() }
        await gate.waitUntilHolding()
        let two = Task { await redo(f) }
        await eventually { f.executor.undoWaiters.count == 1 }
        let three = Task { await f.undo() }
        await eventually { f.executor.undoWaiters.count == 2 }
        gate.release()
        _ = await (one.value, two.value)
        let isBack = await three.value
        checks.expect(isBack && frames(f) == states[1], "Undo, Redo, Undo pressed quickly take back one step, not two")
    }

    /// The person snaps the first window while Redo waits for the second one's slow app.
    private static func aSnapDuringRedo(_ checks: CheckList) async {
        let gate = Gate()
        let f = pair(write: { windows in { frame, window, crossing in
            if window == windows.windows[1] { gate.pass() }
            return windows.write(frame, window, crossing)
        } })
        defer { f.watchers.stop() }
        for index in [1, 0] {
            _ = await f.service.apply(Fixture.rect(CGFloat(index) * 1000 + 500, 700), to: f.windows.windows[index], primaryHeight: 1000,
                                      crossingDisplays: false)
        }
        _ = await f.undo()
        _ = await f.undo()
        gate.arm()
        let redoing = Task { await redo(f) }
        await gate.waitUntilHolding()
        let newer = Fixture.rect(200, 900)
        _ = await f.service.apply(newer, to: f.windows.windows[0], primaryHeight: 1000, crossingDisplays: false)
        gate.release()
        _ = await redoing.value
        let after = await redo(f)
        checks.expect(f.frame(0) == newer && f.frame(1) == Fixture.rect(1500, 700) && after.message == "Nothing to redo",
                      "A move made during a Redo stays, and clears the steps still to be redone")
    }

    private static func aSnapDuringUndo(_ checks: CheckList) async {
        let gate = Gate()
        let f = pair(write: { windows in { frame, window, crossing in
            if window == windows.windows[1] { gate.pass() }
            return windows.write(frame, window, crossing)
        } })
        defer { f.watchers.stop() }
        _ = await f.service.apply(Fixture.rect(1500, 700), to: f.windows.windows[1], primaryHeight: 1000, crossingDisplays: false)
        gate.arm()
        let undoing = Task { await f.undo() }
        await gate.waitUntilHolding()
        _ = await f.service.apply(Fixture.rect(200, 900), to: f.windows.windows[0], primaryHeight: 1000, crossingDisplays: false)
        gate.release()
        _ = await undoing.value
        let after = await redo(f)
        checks.expect(f.frame(1) == halves[1] && after.message == "Nothing to redo", "An Undo with a newer move beside it leaves nothing to redo")
    }

    /// Neither waits for the button: the person asked with a key.
    private static func aHeldButton(_ checks: CheckList) async {
        let f = pair()
        defer { f.watchers.stop() }
        _ = await f.snap(0, to: Fixture.rect(0, 1280))
        let snapped = frames(f)
        f.watchers.mouseDown = { true }
        let undone = await f.undo() && frames(f) == halves, redone = await redo(f)
        checks.expect(undone && redone.ok && frames(f) == snapped, "With a mouse button held, Redo does what Undo does")
    }

    private static func pendingWork(_ checks: CheckList) async {
        let f = pair()
        defer { f.watchers.stop() }
        _ = await f.snap(0, to: Fixture.rect(0, 1280))
        _ = await f.undo()
        f.executor.tileScan = .init(command: .tile, placements: 0)
        let busy = await redo(f)
        f.executor.tileScan = nil
        checks.expect(busy.message == "Wait for the current move to finish" && frames(f) == halves, "A Tile about to move its windows is newer than anything undone")
        let after = await redo(f)
        checks.expect(after.ok, "If that Tile moves nothing, the step is still there")
    }
}
