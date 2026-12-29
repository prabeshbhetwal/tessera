import CoreGraphics
import Testing
@testable import TesseraCore

@Suite struct WindowDragTrackerTests {
    private typealias Action = WindowDragTracker.Action
    private static let own = CGRect(x: 0, y: 0, width: 960, height: 1170), other = CGRect(x: 960, y: 0, width: 960, height: 1170)
    private static let grip = CGPoint(x: 400, y: 1160)

    private func plan(snap: DragSnapSettings = DragFixture.on, system: SystemTiling = .off, swaps: Bool = true,
                      displays: [DisplayContext] = DragFixture.both) -> WindowDragTracker.Plan {
        let board = SwapBoard(slots: [Self.own, Self.other], sightings: [.init(frame: Self.other, slot: 1)],
                              usable: DragFixture.left.visibleFrame, gap: 0)
        return .init(displays: displays, snap: snap, system: system, board: swaps ? board : nil)
    }

    /// A window that has started to move with the pointer, with nothing planned yet.
    private func moving() -> WindowDragTracker {
        var tracker = WindowDragTracker()
        #expect(tracker.down(at: Self.grip) == [])
        #expect(tracker.dragged(to: CGPoint(x: 401, y: 1160), time: 0) == [.find(Self.grip)])
        #expect(tracker.found(Self.own, press: tracker.press) == [])
        #expect(tracker.dragged(to: CGPoint(x: 420, y: 1160), time: 0.1) == [.measure])
        #expect(tracker.measured(Self.own.offsetBy(dx: 18, dy: 0), press: tracker.press) == [.began])
        return tracker
    }

    private func dragging(_ plan: WindowDragTracker.Plan) -> WindowDragTracker {
        var tracker = moving()
        #expect(tracker.prepared(plan, press: tracker.press, time: 0.1) == [])
        return tracker
    }

    private let overOther = CGPoint(x: 1400, y: 600)

    @Test func droppingOnAnotherTileSwaps() {
        var tracker = dragging(plan())
        #expect(tracker.dragged(to: overOther, time: 1) == [.show(.swap(slot: 1))])
        #expect(tracker.dragged(to: CGPoint(x: 1410, y: 610), time: 1.1) == [], "Nothing new to draw")
        #expect(tracker.up(at: CGPoint(x: 1410, y: 610), time: 1.2) == [.drop(.swap(slot: 1))])
        #expect(tracker.dragged(to: overOther, time: 2) == [], "Finished until the next press")
    }

    @Test func passingOverWithoutLettingGoDoesNothing() {
        var tracker = dragging(plan())
        _ = tracker.dragged(to: overOther, time: 1)
        #expect(tracker.dragged(to: CGPoint(x: 300, y: 600), time: 1.1) == [.show(nil)])
        #expect(tracker.up(at: CGPoint(x: 300, y: 600), time: 1.2) == [.ended])
    }

    /// The release can be somewhere the last movement wasn't.
    @Test func onlyWhatWasShownHappens() {
        var tracker = dragging(plan())
        #expect(tracker.up(at: overOther, time: 1) == [.ended])
        tracker = dragging(plan())
        _ = tracker.dragged(to: overOther, time: 1)
        #expect(tracker.up(at: CGPoint(x: 300, y: 600), time: 1.1) == [.ended])
    }

    @Test func draggingAnEdgeIsNoWindowDrag() {
        for resized in [CGRect(x: 0, y: 0, width: 980, height: 1170), CGRect(x: 20, y: 0, width: 940, height: 1170)] {
            var tracker = WindowDragTracker()
            _ = tracker.down(at: Self.grip)
            _ = tracker.dragged(to: CGPoint(x: 401, y: 1160), time: 0)
            _ = tracker.found(Self.own, press: tracker.press)
            _ = tracker.dragged(to: CGPoint(x: 420, y: 1160), time: 0.1)
            #expect(tracker.measured(resized, press: tracker.press) == [])
            #expect(!tracker.isDragging && tracker.dragged(to: overOther, time: 1) == [])
            #expect(tracker.up(at: overOther, time: 2) == [])
        }
    }

    /// Selecting text or moving a file: the window under the pointer stays, and Tessera soon stops looking.
    @Test func aStillWindowIsSoonLeftAlone() {
        var tracker = WindowDragTracker(), looks = 0
        _ = tracker.down(at: Self.grip)
        _ = tracker.dragged(to: CGPoint(x: 401, y: 1160), time: 0)
        _ = tracker.found(Self.own, press: tracker.press)
        for step in 1...500 {
            let actions = tracker.dragged(to: CGPoint(x: 410 + CGFloat(step), y: 600), time: Double(step) * 0.06)
            #expect(actions.isEmpty || actions == [.measure])
            looks += actions.count
            if !actions.isEmpty { #expect(tracker.measured(Self.own, press: tracker.press) == []) }
        }
        #expect(looks == WindowDragTracker.maxMeasures)
        #expect(tracker.up(at: overOther, time: 40) == [])
    }

    @Test func looksAreSpacedOut() {
        var tracker = WindowDragTracker()
        _ = tracker.down(at: Self.grip)
        _ = tracker.dragged(to: CGPoint(x: 401, y: 1160), time: 0)
        #expect(tracker.dragged(to: CGPoint(x: 450, y: 1160), time: 0.01) == [], "The window hasn't been found yet")
        _ = tracker.found(Self.own, press: tracker.press)
        #expect(tracker.dragged(to: CGPoint(x: 450, y: 1160), time: 0.02) == [.measure])
        #expect(tracker.dragged(to: CGPoint(x: 460, y: 1160), time: 0.5) == [], "One look at a time")
        _ = tracker.measured(Self.own, press: tracker.press)
        #expect(tracker.dragged(to: CGPoint(x: 470, y: 1160), time: 0.03) == [])
        #expect(tracker.dragged(to: CGPoint(x: 470, y: 1160), time: 0.08) == [.measure])
    }

    @Test func aWindowMovingByItselfIsNotDragged() {
        var tracker = WindowDragTracker()
        _ = tracker.down(at: Self.grip)
        _ = tracker.dragged(to: CGPoint(x: 401, y: 1160), time: 0)
        _ = tracker.found(Self.own, press: tracker.press)
        _ = tracker.dragged(to: CGPoint(x: 500, y: 1160), time: 0.1)
        #expect(tracker.measured(Self.own.offsetBy(dx: -80, dy: 0), press: tracker.press) == [])
        #expect(!tracker.isDragging)
    }

    @Test func outerEdgesActAtOnce() {
        var tracker = dragging(plan(swaps: false))
        let target = EdgeSnapTarget(action: .leftHalf, display: DragFixture.left.id.storageKey, isShared: false)
        #expect(tracker.dragged(to: CGPoint(x: 0, y: 600), time: 1) == [.show(.snap(target))])
        #expect(tracker.up(at: CGPoint(x: 0, y: 600), time: 1.01) == [.drop(.snap(target))])
    }

    @Test func sharedEdgesNeedThePointerToRest() {
        let target = EdgeSnapTarget(action: .rightHalf, display: DragFixture.left.id.storageKey, isShared: true)
        // Crossing over, at any speed that doesn't stop.
        var tracker = dragging(plan(swaps: false))
        for step in 0..<20 {
            let actions = tracker.dragged(to: CGPoint(x: 1900 + CGFloat(step) * 3, y: 600 + CGFloat(step) * 12), time: 1 + Double(step) * 0.1)
            #expect(!actions.contains { if case .show = $0 { true } else { false } })
        }
        #expect(tracker.up(at: CGPoint(x: 1960, y: 840), time: 3) == [.ended])

        tracker = dragging(plan(swaps: false))
        #expect(tracker.dragged(to: CGPoint(x: 1915, y: 600), time: 1) == [.wait(until: 1.5)])
        #expect(tracker.up(at: CGPoint(x: 1915, y: 600), time: 1.2) == [.ended], "Let go before the pause")

        tracker = dragging(plan(swaps: false))
        _ = tracker.dragged(to: CGPoint(x: 1915, y: 600), time: 1)
        #expect(tracker.rested(press: tracker.press, time: 1.5) == [.show(.snap(target))], "With the pointer still, no event comes")
        #expect(tracker.dragged(to: CGPoint(x: 1916, y: 700), time: 1.6) == [], "It may move along the edge")
        #expect(tracker.up(at: CGPoint(x: 1916, y: 700), time: 1.7) == [.drop(.snap(target))])

        tracker = dragging(plan(swaps: false))
        _ = tracker.dragged(to: CGPoint(x: 1915, y: 600), time: 1)
        _ = tracker.rested(press: tracker.press, time: 1.5)
        #expect(tracker.dragged(to: CGPoint(x: 1930, y: 600), time: 1.6).contains(.show(nil)), "Crossing over cancels it")
    }

    @Test func thePauseIsTheOneChosen() {
        var snap = DragFixture.on
        snap.sharedEdgePause = 1.2
        var tracker = dragging(plan(snap: snap, swaps: false))
        #expect(tracker.dragged(to: CGPoint(x: 1915, y: 600), time: 1) == [.wait(until: 2.2)])
        #expect(tracker.rested(press: tracker.press, time: 1.6) == [])
    }

    @Test func cancellingEndsTheDragForGood() {
        var tracker = dragging(plan())
        _ = tracker.dragged(to: overOther, time: 1)
        #expect(tracker.cancel() == [.ended])
        #expect(tracker.dragged(to: overOther, time: 1.1) == [] && tracker.up(at: overOther, time: 1.2) == [])
    }

    @Test func aLostReleaseMovesNothing() {
        var tracker = dragging(plan())
        _ = tracker.dragged(to: overOther, time: 1)
        #expect(tracker.checked(isDown: true, press: tracker.press) == [])
        #expect(tracker.checked(isDown: false, press: tracker.press) == [], "The release may only be late")
        #expect(tracker.checked(isDown: false, press: tracker.press) == [.ended])
        #expect(tracker.up(at: overOther, time: 9) == [])
        // Or the next press arrives first.
        tracker = dragging(plan())
        _ = tracker.dragged(to: overOther, time: 1)
        #expect(tracker.down(at: Self.grip) == [.ended])
        #expect(tracker.up(at: overOther, time: 2) == [])
    }

    @Test func answersForAnEarlierPressAreIgnored() {
        var tracker = WindowDragTracker()
        _ = tracker.down(at: Self.grip)
        _ = tracker.dragged(to: CGPoint(x: 401, y: 1160), time: 0)
        let first = tracker.press
        _ = tracker.up(at: Self.grip, time: 0.1)
        _ = tracker.down(at: Self.grip)
        _ = tracker.dragged(to: CGPoint(x: 401, y: 1160), time: 0.2)
        _ = tracker.found(Self.own, press: first)
        #expect(tracker.dragged(to: CGPoint(x: 450, y: 1160), time: 0.3) == [], "The new press has found no window yet")
        #expect(tracker.prepared(plan(), press: first, time: 0.3) == [] && tracker.rested(press: first, time: 1) == [])
    }

    @Test func aWindowToLeaveAloneStaysLeftAlone() {
        var tracker = moving()
        #expect(tracker.prepared(nil, press: tracker.press, time: 0.2) == [.ended])
        #expect(tracker.dragged(to: overOther, time: 1) == [] && tracker.up(at: overOther, time: 2) == [])
    }

    @Test func macOSKeepsItsOwnPlaces() {
        // Over the other tile, but at the edge where macOS would tile the window.
        var tracker = dragging(plan(system: SystemTiling(sides: true, top: true), displays: [DragFixture.left]))
        #expect(tracker.dragged(to: CGPoint(x: 1915, y: 600), time: 1) == [])
        #expect(tracker.dragged(to: overOther, time: 1.1) == [.show(.swap(slot: 1))])
        tracker = dragging(plan(system: SystemTiling(option: true)))
        #expect(tracker.dragged(to: overOther, time: 1, option: true) == [])
        #expect(tracker.dragged(to: overOther, time: 1.1) == [.show(.swap(slot: 1))])
        #expect(tracker.up(at: overOther, time: 1.2, option: true) == [.ended])
    }
}
