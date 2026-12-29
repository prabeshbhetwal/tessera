import AppKit
import os
import TesseraCore

/// A Redo that takes two presses to finish, and steps whose windows have closed although their app still answers (PRO-212).
@MainActor
extension VerifyRedo {
    static func presses(_ checks: CheckList) async {
        await finishedOnASecondPress(checks)
        await movedInBetween(checks)
        await closedButAnswering(checks)
        await closedBesideAnOpenOne(checks)
    }

    /// The first window refuses and the second takes only the size, so nothing counts as redone until the second press.
    private static func finishedOnASecondPress(_ checks: CheckList) async {
        let refusing = OSAllocatedUnfairLock(initialState: false)
        let f = pair(write: { windows in { frame, window, crossing in
            guard refusing.withLock({ $0 }), let now = windows.read(window) else { return windows.write(frame, window, crossing) }
            if window == windows.windows[0] { return false }
            return windows.write(CGRect(origin: now.origin, size: frame.size), window, crossing)
        } })
        defer { f.watchers.stop() }
        _ = await f.snap(0, to: Fixture.rect(0, 1280))
        let snapped = frames(f), learned = f.saved([0, 1])
        _ = await f.undo()
        refusing.withLock { $0 = true }
        let refused = await redo(f), halfway = frames(f)
        refusing.withLock { $0 = false }
        let finished = await redo(f)
        checks.expect(!refused.ok && halfway[0] == halves[0] && halfway[1] != halves[1] && finished.ok && frames(f) == snapped
                          && learned != nil && f.saved([0, 1]) == learned, "A Redo that stopped halfway finishes on the next press")
        _ = await f.undo()
        checks.expect(frames(f) == halves && f.saved([0, 1]) == nil, "One Undo takes back both presses, split included")
    }

    /// The first window goes and the second stays. Then the first is moved again.
    private static func movedInBetween(_ checks: CheckList) async {
        // Without desk remembering nothing hears a drag, so only where the window stands gives it away.
        for (byHand, isHeard) in [(true, true), (true, false), (false, true)] {
            let refusing = OSAllocatedUnfairLock(initialState: false)
            let f = pair(write: { windows in { frame, window, crossing in
                window == windows.windows[1] && refusing.withLock { $0 } ? false : windows.write(frame, window, crossing)
            } })
            defer { f.watchers.stop() }
            _ = await f.snap(0, to: Fixture.rect(0, 1280))
            let snapped = frames(f)
            _ = await f.undo()
            refusing.withLock { $0 = true }
            _ = await redo(f)
            refusing.withLock { $0 = false }
            let moved = Fixture.rect(200, 900)
            if byHand {
                // As `DeskRecorder.movedByHand` says it.
                VerifySnapFollowing.set(f, 0, to: moved)
                if isHeard { f.service.moves.add() }
                let finished = await redo(f), rest = f.frame(1)
                _ = await f.undo()
                checks.expect(finished.ok && rest == snapped[1] && frames(f) == [moved, halves[1]],
                              "After a move by hand in between\(isHeard ? "" : " that nothing heard"), Undo takes back only the last press")
            } else {
                _ = await f.service.apply(moved, to: f.windows.windows[0], primaryHeight: 1000, crossingDisplays: false)
                let late = await redo(f)
                _ = await f.undo()
                checks.expect(late.message == "Nothing to redo" && f.frame(0) == snapped[0], "A newer command in between ends the Redo, and has its own Undo")
            }
        }
    }

    private struct Absence {
        let name: String
        var isClosed = false, isListed: Bool? = false, isHidden = false, isOnADesktop = false
    }

    /// The window of the next step is off screen, and its app still gives its frame and takes a new one.
    private static func closedButAnswering(_ checks: CheckList) async {
        let absences = [Absence(name: "closed", isClosed: true), Absence(name: "minimised", isListed: true),
                        Absence(name: "hidden", isHidden: true), Absence(name: "on another desktop", isOnADesktop: true),
                        Absence(name: "of an app that doesn’t say", isListed: nil)]
        let goals = [Fixture.rect(0, 1280), Fixture.rect(2560, 1280)]
        /// Moves the first window and then the second, undoes both, and takes the first off screen.
        func undone(_ absence: Absence) async -> Fixture {
            let f = pair()
            for index in goals.indices {
                _ = await f.service.apply(goals[index], to: f.windows.windows[index], primaryHeight: 1000, crossingDisplays: false)
            }
            _ = await f.undo()
            _ = await f.undo()
            let window = f.windows.windows[0], id = window.windowID!
            f.windows.state.withLock { $0.frontToBack.removeAll { $0 == window } }
            if let isListed = absence.isListed { f.listed.withLock { $0[window.pid] = isListed ? [id] : [] } }
            if absence.isHidden { f.hiddenApps.withLock { _ = $0.insert(window.pid) } }
            if !absence.isOnADesktop { f.tabs.withLock { _ = $0.insert(id) } }
            return f
        }
        for absence in absences {
            let f = await undone(absence)
            defer { f.watchers.stop() }
            let redone = await redo(f)
            let expected = absence.isClosed ? [halves[0], goals[1]] : [goals[0], halves[1]]
            checks.expect(redone.ok && frames(f) == expected,
                          absence.isClosed ? "Redo passes over a closed window whose app still answers for it" : "It doesn’t take a window \(absence.name) for a closed one")
        }
        let f = await undone(absences[0])
        defer { f.watchers.stop() }
        let moved = halves[1].offsetBy(dx: -60, dy: 0)
        VerifySnapFollowing.set(f, 1, to: moved)
        let refused = await redo(f)
        checks.expect(refused.message == "Nothing to redo" && frames(f) == [halves[0], moved], "The step after it is still checked for a move by hand")
    }

    /// One command moved both windows. The first has closed since, and its app takes a new frame for it or refuses.
    private static func closedBesideAnOpenOne(_ checks: CheckList) async {
        for refuses in [false, true] {
            let isClosed = OSAllocatedUnfairLock(initialState: false), written = OSAllocatedUnfairLock(initialState: 0)
            let f = pair(write: { windows in { frame, window, crossing in
                guard window == windows.windows[0], isClosed.withLock({ $0 }) else { return windows.write(frame, window, crossing) }
                written.withLock { $0 += 1 }
                return refuses ? false : windows.write(frame, window, crossing)
            } })
            defer { f.watchers.stop() }
            _ = await f.snap(0, to: Fixture.rect(0, 1280))
            let snapped = frames(f)
            _ = await f.undo()
            let window = f.windows.windows[0], id = window.windowID!
            f.windows.state.withLock { $0.frontToBack.removeAll { $0 == window } }
            f.listed.withLock { $0[window.pid] = [] }
            f.tabs.withLock { _ = $0.insert(id) }
            isClosed.withLock { $0 = true }
            let redone = await redo(f), after = frames(f)
            let isNamed = redone.message?.contains("back in place") == true
            checks.expect(snapped[1] != halves[1] && redone.ok && !isNamed && after == [halves[0], snapped[1]] && written.withLock { $0 } == 0,
                          "Redo leaves out a closed window whose app \(refuses ? "refuses" : "still moves it"), and doesn’t name it")
            _ = await f.undo()
            checks.expect(frames(f) == halves && written.withLock { $0 } == 0, "Undoing that Redo leaves it alone too")
        }
    }
}
