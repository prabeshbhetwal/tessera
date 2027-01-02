import AppKit
import os
import TesseraCore

/// Rows the window server would list besides the fixture's own, such as a picture-in-picture window.
final class OverlayRows: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock<[[String: Any]]>(uncheckedState: [])
    var rows: [[String: Any]] { state.withLockUnchecked { $0 } }

    func add(_ frame: CGRect, layer: Int, id: CGWindowID, height: CGFloat, pid: pid_t = 4242) {
        let bounds = CoordinateSpace.toAX(frame, primaryHeight: height)
        state.withLockUnchecked {
            $0.insert([kCGWindowLayer as String: layer, kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid,
                       kCGWindowBounds as String: bounds.dictionaryRepresentation], at: 0)
        }
    }
}

/// Stands in for a Space change that happens in the middle of a move.
final class SpaceBox: @unchecked Sendable { var space: OSAllocatedUnfairLock<UInt64>? }

/// The second review of dragging: what it did when the hand and the window server weren't tidy.
@MainActor
extension VerifyWindowDrags {
    static let halves = [Fixture.rect(0, 1920), Fixture.rect(1920, 1920)]

    static func reviewed(_ checks: CheckList) async {
        await exactDropsStillUndo(checks)
        await coveredTiles(checks)
        await briskDrags(checks)
        await lateMovedNotification(checks)
        await watcherDoesNotAct(checks)
        await cancelledAtTheLastMoment(checks)
        await honestFailures(checks)
    }

    private static func tiled(_ frames: [CGRect], overlay: OverlayRows = OverlayRows(), read: (@Sendable (WindowRef) -> CGRect?)? = nil,
                              write: Fixture.Write? = nil) -> (ClosePriorityFixture, ExecutorFixture) {
        let windows = ClosePriorityFixture(Array(zip(apps, frames)), frontToBack: Array(frames.indices))
        let f = Fixture(windows, read: read, write: write, rows: { overlay.rows + windows.windowServerRows() })
        f.watchers.watch(windows.visible(), display: f.display)
        return (windows, f)
    }

    /// The hand put the window exactly where it was to go, so nothing needs writing, and Undo still has to go back.
    private static func exactDropsStillUndo(_ checks: CheckList) async {
        var (_, f) = tiled(halves)
        var hand = DragHand(f)
        await hand.pickUp()
        await hand.carry(to: middle(halves[1]))
        hand.place(halves[1], of: 0)
        await hand.letGo(at: middle(halves[1]))
        checks.expect(same(hand.frames, [halves[1], halves[0]]), "A window dropped exactly in the other's place still swaps")
        var undone = await f.undo()
        checks.expect(undone && same(hand.frames, halves), "And one Undo puts both back where they were before the drag")
        hand.close()

        let loose = CGRect(x: 600, y: 0, width: 1920, height: 1000)
        let windows = ClosePriorityFixture([(apps[0], loose)], frontToBack: [0])
        f = Fixture(windows)
        f.model.settings.dragSnap.enabled = true
        hand = DragHand(f)
        await hand.pickUp()
        await hand.carry(to: CGPoint(x: 0, y: 500))
        hand.place(halves[0], of: 0)
        await hand.letGo(at: CGPoint(x: 0, y: 500))
        let shown = hand.results.first?.ok == true
        undone = await f.undo()
        checks.expect(shown && undone && same(hand.frames, [loose]), "A window dropped exactly on an edge's place goes back to before the drag, too")
        hand.close()
    }

    private static func coveredTiles(_ checks: CheckList) async {
        let overlay = OverlayRows(), height = Fixture.rect(0, 1).height
        // Over the other tile from the start: a picture in picture, say.
        overlay.add(CGRect(x: 2400, y: 200, width: 800, height: 500), layer: 3, id: 9001, height: height)
        var (_, f) = tiled(halves, overlay: overlay)
        var hand = DragHand(f)
        await hand.pickUp()
        await hand.carry(to: CGPoint(x: 2800, y: 400))
        checks.expect(hand.shown == nil, "A tile with an always-on-top window over the pointer isn't lit")
        await hand.letGo(at: CGPoint(x: 2800, y: 400))
        checks.expect(hand.results.isEmpty && WindowService.matches(f.frame(1), halves[1]), "And dropping there swaps nothing")
        hand.close()

        // It arrives after the tile was lit, and before the drop.
        let later = OverlayRows()
        (_, f) = tiled(halves, overlay: later)
        hand = DragHand(f)
        await hand.pickUp()
        await hand.carry(to: CGPoint(x: 2800, y: 400))
        let lit = hand.shown != nil
        later.add(CGRect(x: 2400, y: 200, width: 800, height: 500), layer: 3, id: 9002, height: height)
        await hand.letGo(at: CGPoint(x: 2800, y: 400))
        checks.expect(lit && hand.results.first?.ok == false && hand.results.first?.message?.contains("another window is over") == true
                      && same(hand.frames, halves), "A window that came over it before the drop stops the swap, and both stay put")
        hand.close()

        // The system's own overlays (status items, the Dock) hide nothing worth swapping.
        let system = OverlayRows()
        system.add(CGRect(x: 1900, y: 0, width: 1940, height: 1000), layer: 25, id: 9003, height: height)
        (_, f) = tiled(halves, overlay: system)
        hand = DragHand(f)
        await hand.drag(to: middle(halves[1]))
        checks.expect(same(hand.frames, [halves[1], halves[0]]), "A system overlay doesn't stop every swap")
        hand.close()
    }

    private static func briskDrags(_ checks: CheckList) async {
        var (_, f) = tiled(halves)
        var hand = DragHand(f)
        await hand.pickUp(briskly: true)
        await hand.carry(to: middle(halves[1]))
        let lit = hand.shown?.frame == halves[1]
        await hand.letGo(at: middle(halves[1]))
        var undone = await f.undo()
        checks.expect(lit && hand.results.first?.ok == true && undone && same(hand.frames, halves),
                      "A window that has already moved a long way when it is looked for is still picked up, and Undo goes to before")
        hand.close()

        let loose = CGRect(x: 600, y: 100, width: 1400, height: 700)
        let windows = ClosePriorityFixture([(apps[0], loose)], frontToBack: [0])
        f = Fixture(windows)
        f.model.settings.dragSnap.enabled = true
        hand = DragHand(f)
        await hand.pickUp(briskly: true)
        await hand.carry(to: CGPoint(x: 3839, y: 500))
        await hand.letGo(at: CGPoint(x: 3839, y: 500))
        let snapped = WindowService.matches(f.frame(0), Fixture.rect(1920, 1920))
        undone = await f.undo()
        checks.expect(snapped && undone && same(hand.frames, [loose]), "The same for a snap to an edge")
        hand.close()
    }

    /// A slow app's first moved notification arrives after Tessera has planned the drag, and takes the layout for the hand.
    private static func lateMovedNotification(_ checks: CheckList) async {
        let (_, f) = tiled(halves)
        f.model.settings.dragSnap.enabled = true
        let hand = DragHand(f)
        defer { hand.close() }
        await hand.pickUp()
        let planned = f.service.mutationContext.capture()
        f.watchers.handAdjusted(f.key)
        let bumped = !f.service.mutationContext.isCurrent(planned, on: [f.key])
        await hand.carry(to: middle(halves[1]))
        await hand.letGo(at: middle(halves[1]))
        checks.expect(bumped && hand.results.first?.ok == true && same(hand.frames, [halves[1], halves[0]]),
                      "A drop still counts when the app reports the drag's first move late")
    }

    /// The hand's move was noticed, and its debounce ends while the drop waits on another button: it mustn't act first.
    private static func watcherDoesNotAct(_ checks: CheckList) async {
        let held = OSAllocatedUnfairLock(initialState: false), early = OSAllocatedUnfairLock(initialState: 0)
        let windows = ClosePriorityFixture(Array(zip(apps, halves)), frontToBack: [0, 1])
        let f = Fixture(windows, write: { goal, window, crossing in
            if held.withLock({ $0 }) { early.withLock { $0 += 1 } }
            return windows.write(goal, window, crossing)
        })
        f.watchers.watch(windows.visible(), display: f.display)
        f.watchers.mouseDown = { held.withLock { $0 } }
        let hand = DragHand(f)
        defer { hand.close() }
        await hand.pickUp()
        await hand.carry(to: middle(halves[1]))
        f.watchers.watchers[f.key]?.handle(kAXMovedNotification, element: windows.windows[0].element)
        held.withLock { $0 = true }
        let letting = Task { await hand.letGo(at: middle(halves[1])) }
        try? await Task.sleep(for: .milliseconds(500))
        let watcher = f.watchers.watchers[f.key]
        checks.expect(watcher?.adjusting == false, "From the drop, the watcher no longer waits to act on the hand's move")
        try? await Task.sleep(for: .milliseconds(700))  // past its debounce
        held.withLock { $0 = false }
        await letting.value
        checks.expect(early.withLock { $0 } == 0 && same(hand.frames, [halves[1], halves[0]]),
                      "Nothing moves under the held button, and the drop wins")
    }

    private static func cancelledAtTheLastMoment(_ checks: CheckList) async {
        var (_, f) = tiled(halves)
        var hand = DragHand(f)
        await hand.pickUp()
        await hand.carry(to: middle(halves[1]))
        var dropped = f.frame(0)
        hand.controller.escape()
        await hand.letGo(at: middle(halves[1]))
        checks.expect(f.frame(0) == dropped && f.frame(1) == halves[1] && hand.results.isEmpty, "Esc just before the release wins")
        hand.close()

        let held = OSAllocatedUnfairLock(initialState: true)
        (_, f) = tiled(halves)
        f.watchers.mouseDown = { held.withLock { $0 } }
        hand = DragHand(f)
        await hand.pickUp()
        await hand.carry(to: middle(halves[1]))
        dropped = f.frame(0)
        let letting = Task { await hand.letGo(at: middle(halves[1])) }
        try? await Task.sleep(for: .milliseconds(250))
        hand.controller.escape()
        held.withLock { $0 = false }
        await letting.value
        checks.expect(f.frame(0) == dropped && f.frame(1) == halves[1], "Esc after the release, while it waits for another button, wins too")
        hand.close()

        (_, f) = tiled(halves)
        hand = DragHand(f)
        await hand.pickUp()
        await hand.carry(to: middle(halves[1]))
        dropped = f.frame(0)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        await eventually { hand.shown == nil }
        await hand.letGo(at: middle(halves[1]))
        checks.expect(f.frame(0) == dropped && f.frame(1) == halves[1] && hand.results.isEmpty, "Going to sleep ends the drag with nothing moved")
        hand.close()
    }

    private static func honestFailures(_ checks: CheckList) async {
        // The other app refuses, and then can't be read: nobody knows where it is.
        let unreadable = OSAllocatedUnfairLock(initialState: false)
        let first = ClosePriorityFixture(Array(zip(apps, halves)), frontToBack: [0, 1])
        let second = first.windows[1]
        let f = Fixture(first, read: { window in unreadable.withLock { $0 } && window == second ? nil : first.read(window) },
                        write: { goal, window, crossing in
                            if window == second { unreadable.withLock { $0 = true }; return false }
                            return first.write(goal, window, crossing)
                        })
        f.watchers.watch(first.visible(), display: f.display)
        let hand = DragHand(f)
        await hand.drag(to: middle(halves[1]))
        let message = hand.results.first?.message ?? ""
        checks.expect(message.contains("couldn’t check") && !message.contains("both are back"), "A window that can't be read isn't called back where it was")
        hand.close()

        // A Space changes mid-move, so nothing is put back: and nothing says it was.
        let box = SpaceBox()
        let third = ClosePriorityFixture(Array(zip(apps, halves)), frontToBack: [0, 1])
        let fourth = third.windows[1]
        let g = Fixture(third, write: { goal, window, crossing in
            if window == fourth { box.space?.withLock { $0 = 2 }; return false }
            return third.write(goal, window, crossing)
        })
        box.space = g.space
        g.watchers.watch(third.visible(), display: g.display)
        let other = DragHand(g)
        await other.drag(to: middle(halves[1]))
        let said = other.results.first?.message ?? ""
        checks.expect(other.results.first?.ok == false && !said.contains("both are back") && !said.isEmpty,
                      "After a Space change, nothing claims the windows are back")
        other.close()
    }
}
