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

    /// Pressed on the title bar, with the window seen before the pointer moved.
    private func pressed(at point: CGPoint = grip) -> WindowDragTracker {
        var tracker = WindowDragTracker()
        #expect(tracker.down(at: point) == [.look(point)])
        #expect(tracker.found(Self.own, at: 0.01, press: tracker.press) == [])
        return tracker
    }

    /// A window that has started to move with the pointer, with nothing planned yet.
    private func moving() -> WindowDragTracker {
        var tracker = pressed()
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
            var tracker = pressed()
            _ = tracker.dragged(to: CGPoint(x: 420, y: 1160), time: 0.1)
            #expect(tracker.measured(resized, press: tracker.press) == [])
            #expect(!tracker.isDragging && tracker.dragged(to: overOther, time: 1) == [])
            #expect(tracker.up(at: overOther, time: 2) == [])
        }
    }

    /// Moving a file or selecting text: the window stays, so nothing can come of it, however far the pointer goes.
    @Test(arguments: [5.0, 8, 30, 500]) func aStillWindowIsNeverDragged(distance: Double) {
        var tracker = pressed(at: CGPoint(x: 400, y: 600)), looks = 0
        for step in 1...400 {
            let point = CGPoint(x: 400 + distance * min(1, Double(step) / 10), y: 600)
            let actions = tracker.dragged(to: point, time: 0.02 + Double(step) * 0.06)
            #expect(actions.isEmpty || actions == [.measure])
            looks += actions.count
            if !actions.isEmpty { #expect(tracker.measured(Self.own, press: tracker.press) == []) }
        }
        #expect(!tracker.isDragging && looks == WindowDragTracker.maxMeasures, "And Tessera soon stops looking")
        #expect(tracker.up(at: overOther, time: 40) == [])
    }

    @Test func aWindowThatOnlyTwitchesIsNotDragged() {
        var tracker = pressed()
        _ = tracker.dragged(to: CGPoint(x: 700, y: 1160), time: 0.1)
        #expect(tracker.measured(Self.own.offsetBy(dx: 3, dy: 0), press: tracker.press) == [])
        #expect(!tracker.isDragging)
    }

    @Test func aSlowAppsWindowMayLagFarBehind() {
        var tracker = pressed()
        _ = tracker.dragged(to: CGPoint(x: 700, y: 1160), time: 0.1)
        #expect(tracker.measured(Self.own, press: tracker.press) == [], "It hasn't moved yet")
        _ = tracker.dragged(to: CGPoint(x: 900, y: 1160), time: 0.2)
        #expect(tracker.measured(Self.own.offsetBy(dx: 20, dy: 0), press: tracker.press) == [.began])
    }

    /// Seen once the drag had begun, the window may already have moved, and which one it was is a guess.
    @Test func aLookThatComesTooLateIsNotTrusted() {
        var tracker = WindowDragTracker()
        _ = tracker.down(at: Self.grip)
        #expect(tracker.dragged(to: CGPoint(x: 700, y: 1160), time: 0.1) == [])
        _ = tracker.found(Self.own, at: 0.11, press: tracker.press)
        #expect(tracker.dragged(to: CGPoint(x: 800, y: 1160), time: 0.3) == [] && tracker.up(at: overOther, time: 1) == [])
        // The same when the event is the one held up, and the look's answer gets here first.
        tracker = WindowDragTracker()
        _ = tracker.down(at: Self.grip)
        _ = tracker.found(Self.own, at: 0.11, press: tracker.press)
        #expect(tracker.dragged(to: CGPoint(x: 700, y: 1160), time: 0.1) == [])
        #expect(tracker.dragged(to: CGPoint(x: 800, y: 1160), time: 0.3) == [])
        // The answer may arrive later, as long as the look itself came first.
        tracker = WindowDragTracker()
        _ = tracker.down(at: Self.grip)
        _ = tracker.dragged(to: CGPoint(x: 700, y: 1160), time: 0.1)
        _ = tracker.found(Self.own, at: 0.09, press: tracker.press)
        #expect(tracker.dragged(to: CGPoint(x: 800, y: 1160), time: 0.3) == [.measure])
    }

    @Test func looksAreSpacedOut() {
        var tracker = pressed()
        #expect(tracker.dragged(to: CGPoint(x: 402, y: 1160), time: 0.02) == [], "Hardly moved")
        #expect(tracker.dragged(to: CGPoint(x: 450, y: 1160), time: 0.02) == [.measure])
        #expect(tracker.dragged(to: CGPoint(x: 460, y: 1160), time: 0.5) == [], "One look at a time")
        _ = tracker.measured(Self.own, press: tracker.press)
        #expect(tracker.dragged(to: CGPoint(x: 470, y: 1160), time: 0.03) == [])
        #expect(tracker.dragged(to: CGPoint(x: 470, y: 1160), time: 0.08) == [.measure])
    }

    @Test func aWindowMovingByItselfIsNotDragged() {
        var tracker = pressed()
        _ = tracker.dragged(to: CGPoint(x: 500, y: 1160), time: 0.1)
        #expect(tracker.measured(Self.own.offsetBy(dx: -80, dy: 0), press: tracker.press) == [], "The other way")
        _ = tracker.dragged(to: CGPoint(x: 500, y: 1160), time: 0.2)
        #expect(tracker.measured(Self.own.offsetBy(dx: 400, dy: 0), press: tracker.press) == [], "Further than the pointer")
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
        #expect(tracker.down(at: Self.grip) == [.ended, .look(Self.grip)])
        #expect(tracker.up(at: overOther, time: 2) == [])
    }

    @Test func answersForAnEarlierPressAreIgnored() {
        var tracker = WindowDragTracker()
        _ = tracker.down(at: Self.grip)
        let first = tracker.press
        _ = tracker.up(at: Self.grip, time: 0.1)
        _ = tracker.down(at: Self.grip)
        _ = tracker.found(Self.own, at: 0.05, press: first)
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

    @Test func optionChangesWhatLettingGoWouldDoWithoutMovingTheMouse() {
        var tracker = dragging(plan(system: SystemTiling(option: true)))
        #expect(tracker.dragged(to: overOther, time: 1) == [.show(.swap(slot: 1))])
        #expect(tracker.optionChanged(true, time: 1.1) == [.show(nil)], "macOS tiles with ⌥ held, so nothing of Tessera's is lit")
        #expect(tracker.up(at: overOther, time: 1.2, option: true) == [.ended])
        tracker = dragging(plan(system: SystemTiling(option: true)))
        _ = tracker.dragged(to: overOther, time: 1, option: true)
        #expect(tracker.optionChanged(false, time: 1.1) == [.show(.swap(slot: 1))])
    }

    @Test func aRestBeforeOptionWasHeldNoLongerCounts() {
        let target = EdgeSnapTarget(action: .rightHalf, display: DragFixture.left.id.storageKey, isShared: true)
        var tracker = dragging(plan(system: SystemTiling(option: true), swaps: false))
        _ = tracker.dragged(to: CGPoint(x: 1915, y: 600), time: 1)
        #expect(tracker.rested(press: tracker.press, time: 1.5) == [.show(.snap(target))])
        #expect(tracker.optionChanged(true, time: 1.6) == [.show(nil)])
        let again = tracker.optionChanged(false, time: 1.7)
        #expect(again == [.wait(until: 2.2)], "It has to rest again, not take up where it left off")
    }
}

@Suite struct SwapReportTests {
    private func say(_ windows: [(String, SwapPosition)]) -> String {
        SwapReport.message("Safari", "Notes", reason: "they don’t fit", windows: windows.map { (name: $0.0, position: $0.1) })
    }

    @Test func saysBothAreBackOnlyWhenBothAre() {
        #expect(say([("Safari", .back), ("Notes", .back)]) == "Couldn’t swap Safari and Notes: they don’t fit, so both are back where they were")
        #expect(say([("Safari", .back), ("Notes", .unknown)]) == "Couldn’t swap Safari and Notes: they don’t fit. Tessera couldn’t check where Notes is")
        #expect(say([("Safari", .elsewhere), ("Notes", .back)]) == "Couldn’t swap Safari and Notes: they don’t fit. Safari isn’t back where it was")
        #expect(say([("Safari", .elsewhere), ("Notes", .unknown)]).hasSuffix("Safari isn’t back where it was, and Tessera couldn’t check where Notes is"))
        #expect(!say([("Safari", .unknown), ("Notes", .unknown)]).contains("both are back"))
        #expect(say([("A", .back), ("B", .back), ("C", .back)]).hasSuffix("so all 3 are back where they were"))
    }
}
