import AppKit
import os
import TesseraCore

/// What Redo must not do: write over a hand move made meanwhile, call a half-finished move done, wait for an app it doesn't
/// need, forget its steps over a move that came to nothing, or let a later press go first.
@MainActor
extension VerifyRedo {
    static func care(_ checks: CheckList) async {
        await aHandMoveWhileItLooks(checks)
        await aStoppedGlideAndASizeLimit(checks)
        await aStoppedGlideLeftAstray(checks)
        await onlyTheNextStepIsRead(checks)
        await aClosedMenu(checks)
        await movesThatCameToNothing(checks)
        await aStoppedGlideClearsOlderSteps(checks)
        await pressesKeepTheirOrder(checks)
        await whatItSaysMeanwhile(checks)
    }

    private static func move(_ f: Fixture, _ index: Int, to goal: CGRect, duration: Double = 0) async -> ApplyResult {
        await f.service.apply(goal, to: f.windows.windows[index], primaryHeight: 1000, crossingDisplays: false, duration: duration)
    }

    /// Starts a glide, has Undo stop it partway, and waits for both.
    private static func stopPartway(_ f: Fixture, _ index: Int, to goal: CGRect) async {
        let start = f.frame(index)
        let glide = Task { await move(f, index, to: goal, duration: 8) }
        await eventually { abs(f.frame(index).minX - start.minX) + abs(f.frame(index).width - start.width) > 60 }
        _ = await f.undo()
        _ = await glide.value
    }

    /// The first window is seen in its place, then moved by hand while the second one's slow app keeps Redo waiting.
    private static func aHandMoveWhileItLooks(_ checks: CheckList) async {
        for both in [true, false] {
            let gate = Gate(), looks = OSAllocatedUnfairLock(initialState: 0)
            let slow = both ? 1 : 0
            let f = pair(read: { windows in { window in
                let frame = windows.read(window)
                if window == windows.windows[0] { looks.withLock { $0 += 1 } }
                if window == windows.windows[slow] { gate.pass() }
                return frame
            } })
            defer { f.watchers.stop() }
            if both { _ = await f.snap(0, to: Fixture.rect(0, 1280)) } else { _ = await move(f, 0, to: Fixture.rect(0, 1280)) }
            let done = frames(f)
            // A step beyond it whose own window stays put.
            _ = await move(f, 1, to: Fixture.rect(2000, 700))
            _ = await f.undo()
            _ = await f.undo()
            looks.withLock { $0 = 0 }
            gate.arm()
            let redoing = Task { await redo(f) }
            await gate.waitUntilHolding()
            await eventually { looks.withLock { $0 } > 0 }
            let byHand = Fixture.rect(300, 1500)
            VerifySnapFollowing.set(f, 0, to: byHand)
            gate.release()
            let answer = await redoing.value, stays = f.frame(0) == byHand
            if both {
                checks.expect(stays && f.frame(1) == done[1] && answer.message?.hasSuffix(" isn’t back in place") == true,
                              "A window moved by hand while Redo is looking stays, and Redo says so")
            } else {
                checks.expect(stays && answer.message == "Nothing to redo", "On its own, that window leaves nothing to redo")
            }
            checks.expect(!(await f.executor.canRedo()), "And that hand move clears the steps beyond it")
        }
    }

    /// The app takes the place but not the size, so the window belongs against the display's edge.
    private static func aStoppedGlideAndASizeLimit(_ checks: CheckList) async {
        let goal = Fixture.rect(2880, 960), start = [Fixture.rect(0, 1920), Fixture.rect(1920, 1920)]
        let usual = pair(start, minimumWidths: [0: 1500])
        defer { usual.watchers.stop() }
        _ = await move(usual, 0, to: goal)
        let f = pair(start, minimumWidths: [0: 1500])
        defer { f.watchers.stop() }
        await stopPartway(f, 0, to: goal)
        let back = f.frame(0), redone = await redo(f)
        checks.expect(back == start[0] && redone.ok && redone.message == nil && f.frame(0) == usual.frame(0) && f.frame(0).maxX == 3840,
                      "Redo of a stopped glide ends where the snap would have when the app keeps its own size")
    }

    /// The app resizes the window but leaves it where it was: a snap calls that a failure, and so must Redo.
    private static func aStoppedGlideLeftAstray(_ checks: CheckList) async {
        let stuck = OSAllocatedUnfairLock(initialState: false)
        let f = pair(write: { windows in { frame, window, crossing in
            guard stuck.withLock({ $0 }), let now = windows.read(window) else { return windows.write(frame, window, crossing) }
            return windows.write(CGRect(origin: now.origin, size: frame.size), window, crossing)
        } })
        defer { f.watchers.stop() }
        let goal = Fixture.rect(2400, 1000)
        await stopPartway(f, 0, to: goal)
        stuck.withLock { $0 = true }
        let refused = await redo(f), left = f.frame(0)
        checks.expect(!refused.ok && refused.message?.hasPrefix("Couldn’t redo the move for ") == true && left != goal,
                      "A window that was resized but never got there isn't called redone")
        stuck.withLock { $0 = false }
        let retried = await redo(f)
        checks.expect(retried.ok && f.frame(0) == goal, "It can be tried again from where it was left")
    }

    private static func onlyTheNextStepIsRead(_ checks: CheckList) async {
        let looked = OSAllocatedUnfairLock(initialState: Set<CGWindowID>())
        let f = pair(read: { windows in { window in
            if let id = window.windowID { looked.withLock { _ = $0.insert(id) } }
            return windows.read(window)
        } })
        defer { f.watchers.stop() }
        _ = await move(f, 0, to: Fixture.rect(0, 1280))
        _ = await move(f, 1, to: Fixture.rect(1500, 700))
        _ = await f.undo()
        _ = await f.undo()
        looked.withLock { $0 = [] }
        // An app busy with a write keeps its write lane. Looking must not wait there.
        let busy = DispatchSemaphore(value: 0), windows = f.windows.windows
        FrameWriteLane.queue(for: windows[0].pid).async { _ = busy.wait(timeout: .now() + 30) }
        var answer: Bool?
        let asking = Task { answer = await f.service.redoState() == .ready }
        await eventually { answer != nil }
        let answered = answer, read = looked.withLock { $0 }
        busy.signal()
        await asking.value
        checks.expect(answered == true, "Whether there is something to redo doesn't wait for a window being written")
        checks.expect(read == Set([windows[0].windowID!]), "Only the windows of the next step are looked at")
    }

    /// What the menu asks stops with it: a look still queued behind a slow app is never made.
    private static func aClosedMenu(_ checks: CheckList) async {
        let looks = OSAllocatedUnfairLock(initialState: 0)
        let f = pair(read: { windows in { window in
            looks.withLock { $0 += 1 }
            return windows.read(window)
        } })
        defer { f.watchers.stop() }
        _ = await move(f, 0, to: Fixture.rect(0, 1280))
        _ = await f.undo()
        looks.withLock { $0 = 0 }
        let busy = DispatchSemaphore(value: 0), lane = PreviewReadLane.queue(for: f.windows.windows[0].pid)
        lane.async { _ = busy.wait(timeout: .now() + 30) }
        var isDone = false
        let asking = Task {
            _ = await f.executor.canRedo()
            isDone = true
        }
        try? await Task.sleep(for: .milliseconds(200))
        let waited = !isDone
        asking.cancel()
        await eventually { isDone }
        let left = isDone
        busy.signal()
        await withCheckedContinuation { continuation in lane.async { continuation.resume() } }
        let made = looks.withLock { $0 }, could = await f.executor.canRedo()
        checks.expect(waited && left && made == 0 && could, "Closing the menu drops the looks still waiting, and keeps the step")
    }

    private static func movesThatCameToNothing(_ checks: CheckList) async {
        let refusing = OSAllocatedUnfairLock(initialState: false)
        let f = pair(write: { windows in { frame, window, crossing in
            refusing.withLock { $0 } ? false : windows.write(frame, window, crossing)
        } })
        defer { f.watchers.stop() }
        _ = await move(f, 0, to: Fixture.rect(0, 1280))
        _ = await f.undo()
        refusing.withLock { $0 = true }
        let refused = await move(f, 1, to: Fixture.rect(1500, 700))
        refusing.withLock { $0 = false }
        let afterRefusal = await f.executor.canRedo()
        checks.expect(refused != .applied(Fixture.rect(1500, 700)) && frames(f) == halves && afterRefusal, "A move its app refuses keeps Redo")

        let usual = HandPause.anyButtonDown
        HandPause.anyButtonDown = { true }
        let held = await WindowMutationScope.$handPause.withValue(HandPause(mouseDown: { true })) {
            await move(f, 1, to: Fixture.rect(1500, 700))
        }
        HandPause.anyButtonDown = usual
        let redone = await redo(f)
        checks.expect(held == .heldByMouse && redone.ok && f.frame(0) == Fixture.rect(0, 1280) && f.frame(1) == halves[1],
                      "So does an automatic move held back before its first write")
    }

    /// A glide that Undo stops has moved its window, so what was undone before it is older work.
    private static func aStoppedGlideClearsOlderSteps(_ checks: CheckList) async {
        for returns in [true, false] {
            let refusing = OSAllocatedUnfairLock(initialState: false)
            let f = pair(write: { windows in { frame, window, crossing in
                refusing.withLock { $0 } ? false : windows.write(frame, window, crossing)
            } })
            defer { f.watchers.stop() }
            _ = await move(f, 0, to: Fixture.rect(0, 1280))
            _ = await f.undo()
            let goal = Fixture.rect(2600, 1240)
            if returns {
                await stopPartway(f, 1, to: goal)
                let first = await redo(f), second = await redo(f)
                checks.expect(first.ok && second.message == "Nothing to redo" && frames(f) == [halves[0], goal],
                              "Redo finishes the glide that Undo stopped, and nothing older")
            } else {
                let glide = Task { await move(f, 1, to: goal, duration: 8) }
                await eventually { f.frame(1).minX > halves[1].minX + 60 }
                refusing.withLock { $0 = true }
                let undone = await f.undo()
                _ = await glide.value
                refusing.withLock { $0 = false }
                let after = await redo(f)
                checks.expect(!undone && after.message == "Nothing to redo" && f.frame(0) == halves[0],
                              "When its app won't take the window back, nothing older can be redone either")
            }
        }
    }

    /// One step, and three presses: Undo takes it, the next Undo finds nothing, and Redo puts it back.
    private static func pressesKeepTheirOrder(_ checks: CheckList) async {
        let gate = Gate()
        let f = pair(write: { windows in { frame, window, crossing in
            gate.pass()
            return windows.write(frame, window, crossing)
        } })
        defer { f.watchers.stop() }
        _ = await move(f, 0, to: Fixture.rect(0, 1280))
        gate.arm()
        let first = Task { await f.undo() }
        await gate.waitUntilHolding()
        // Back to back, as two keys pressed before either gets anywhere.
        let second = Task { await f.undo() }
        let third = Task { await redo(f) }
        await eventually { f.executor.undoWaiters.count == 2 }
        gate.release()
        let undone = await first.value, undoneAgain = await second.value, redone = await third.value
        checks.expect(undone && !undoneAgain && redone.ok && f.frame(0) == Fixture.rect(0, 1280),
                      "An Undo pressed before a Redo goes before it")
    }

    private static func whatItSaysMeanwhile(_ checks: CheckList) async {
        let gate = Gate()
        let f = pair(write: { windows in { frame, window, crossing in
            defer { if window == windows.windows[1] { gate.pass() } }
            return windows.write(frame, window, crossing)
        } })
        defer { f.watchers.stop() }
        _ = await move(f, 0, to: Fixture.rect(0, 1280))
        _ = await f.undo()
        f.model.settings.excludedBundleIDs = ["fixture.a"]
        let excluded = await f.executor.canRedo()
        f.model.settings.excludedBundleIDs = []
        checks.expect(!excluded, "Redo is grey when every app in the step is excluded")
        checks.expect(await f.executor.canRedo(), "And the step is still there once they aren't")

        gate.arm()
        let glide = Task { await move(f, 1, to: Fixture.rect(2600, 1240), duration: 1) }
        await gate.waitUntilHolding()
        let could = await f.executor.canRedo(), during = await redo(f)
        // The same when it begins just after Redo has looked.
        let late = await f.service.redoLast(excluding: [])
        gate.release()
        _ = await glide.value
        let after = await redo(f)
        checks.expect(!could && late == nil && during.message == "Wait for the current move to finish" && f.frame(0) == halves[0],
                      "While a newer move is under way, Redo waits for it and says so")
        checks.expect(after.message == "Nothing to redo" && f.frame(1) == Fixture.rect(2600, 1240), "Once it has landed there is nothing to redo")
    }
}
