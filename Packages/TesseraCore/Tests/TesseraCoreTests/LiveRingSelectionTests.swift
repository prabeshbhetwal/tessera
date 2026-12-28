import CoreGraphics
import Foundation
import Testing

@testable import TesseraCore

@Suite struct LiveRingSelectionTests {
    private static let ring = RingSettings.default

    private static func display(width: CGFloat = 1440) -> DisplayContext {
        DisplayContext(id: DisplayID(vendor: 1, model: 1, serial: 42, uuid: nil),
                       visibleFrame: CGRect(x: 0, y: 0, width: width, height: 900),
                       range: ColumnRange(minCols: 1, maxCols: 4, defaultCols: 2, maxRows: 2, isPortrait: false),
                       profile: DisplayProfile(columns: 2))
    }

    private static func stroke(origin: CGPoint, speed: Double, rate: SampleRate, ring: RingSettings = .default) -> RingStroke {
        var stroke = RingStroke(origin: origin, at: 0)
        for sample in 1...Int(0.20 * rate.hz) {
            let time = Double(sample) / rate.hz
            stroke.move(to: CGPoint(x: origin.x + time * speed, y: origin.y), at: time, ring: ring)
        }
        return stroke
    }

    enum SampleRate: Double, CaseIterable {
        case sparse = 25, trackpad = 120, mouse = 1000
        var hz: Double { rawValue }
    }

    @Test(arguments: [1440.0, 3840.0], SampleRate.allCases)
    func fastRightStillChoosesRightWhenTheCursorStaysInTheLeftColumn(width: Double, rate: SampleRate) {
        let stroke = Self.stroke(origin: CGPoint(x: 200, y: 450), speed: 1300, rate: rate)
        let result = SelectionEngine(ring: Self.ring).select(
            stroke: stroke, cursor: stroke.cursor, displays: [Self.display(width: width)], anchor: nil, at: 0.205
        )
        #expect(result == .wedge(index: 2, action: Self.ring.wedges[2]))
    }

    @Test(arguments: SampleRate.allCases)
    func slowMotionAndARealPauseStartPointing(rate: SampleRate) throws {
        let origin = CGPoint(x: 200, y: 450)
        var silent = Self.stroke(origin: origin, speed: 500, rate: rate)
        #expect(silent.isPointing(at: 0.20, ring: Self.ring))
        var flick = Self.stroke(origin: origin, speed: 1000, rate: rate)
        #expect(!flick.isPointing(at: 0.25, ring: Self.ring))
        let deadline = try #require(flick.pointingDeadline(ring: Self.ring))
        #expect(flick.isPointing(at: deadline, ring: Self.ring))
        flick.move(to: CGPoint(x: 550, y: 450), at: deadline + 0.014, ring: Self.ring)
        #expect(flick.isPointing(at: deadline + 0.014, ring: Self.ring))
        silent.move(to: CGPoint(x: 225, y: 450), at: 0.23, ring: Self.ring)
        #expect(!silent.isPointing(at: 0.23, ring: Self.ring))
    }

    @Test func sustainedDecelerationStartsPointingWithoutAStationarySample() {
        var flick = Self.stroke(origin: CGPoint(x: 200, y: 450), speed: 1300, rate: .trackpad)
        for i in 1...24 {
            let elapsed = Double(i) / 120
            flick.move(to: CGPoint(x: 460 + elapsed * 310, y: 450), at: 0.20 + elapsed, ring: Self.ring)
        }
        #expect(flick.isPointing(at: 0.40, ring: Self.ring))
        #expect(flick.pointingDeadline(ring: Self.ring) == nil)
    }

    @Test func aSustainedCurveOrReversalSlowsOutwardProgress() {
        let origin = CGPoint(x: 200, y: 450)
        var curved = RingStroke(origin: origin, at: 0)
        curved.move(to: CGPoint(x: 350, y: 450), at: 0.05, ring: Self.ring)
        for i in 1...12 {
            let angle = Double(i) * 0.06
            curved.move(to: CGPoint(x: origin.x + 150 * cos(angle), y: origin.y + 150 * sin(angle)),
                        at: 0.05 + Double(i) * 0.012, ring: Self.ring)
        }
        #expect(curved.isPointing(at: 0.195, ring: Self.ring))
        #expect(curved.pointingDeadline(ring: Self.ring) == nil)

        var reversed = RingStroke(origin: origin, at: 0)
        reversed.move(to: CGPoint(x: 480, y: 450), at: 0.075, ring: Self.ring)
        #expect(!reversed.isPointing(at: 0.075, ring: Self.ring))
        for i in 1...8 {
            reversed.move(to: CGPoint(x: 480 - Double(i) * 10, y: 450), at: 0.075 + Double(i) * 0.012, ring: Self.ring)
        }
        #expect(reversed.isPointing(at: 0.172, ring: Self.ring))
        reversed.move(to: origin, at: 0.20, ring: Self.ring)
        let cancelled = SelectionEngine(ring: Self.ring).select(
            stroke: reversed, cursor: origin, displays: [Self.display()], anchor: nil, at: 0.20
        )
        #expect(cancelled == .none)
    }

    @Test func aNormalReleaseAfterAFlickKeepsTheDirection() {
        let flick = Self.stroke(origin: .zero, speed: 1300, rate: .trackpad)
        #expect(!flick.isPointing(at: 0.449, ring: Self.ring))
        #expect(flick.isPointing(at: 0.450, ring: Self.ring))
    }

    @Test func returningFromPointingToTheUpIconRestoresMaximise() {
        let origin = CGPoint(x: 200, y: 450)
        var stroke = RingStroke(origin: origin, at: 0)
        stroke.move(to: CGPoint(x: 200, y: 560), at: 0.50, ring: Self.ring)
        #expect(stroke.isPointing(at: 0.50, ring: Self.ring))
        stroke.move(to: CGPoint(x: 200, y: 535), at: 0.6, ring: Self.ring)
        #expect(stroke.isPointing(at: 0.6, ring: Self.ring))
        stroke.move(to: CGPoint(x: 200, y: 505), at: 0.70, ring: Self.ring)
        let selection = SelectionEngine(ring: Self.ring).select(
            stroke: stroke, cursor: stroke.cursor, displays: [Self.display()], anchor: nil, at: 0.71
        )
        #expect(selection == .wedge(index: 0, action: .maximize))
    }

    @Test func equalTimestampsPreserveFlickDistanceForTheNextInterval() {
        #expect(RingStroke.flickSpeed == 650)
        #expect(RingStroke.speedWindow == 0.032)
        var stroke = RingStroke(origin: .zero, at: 0)
        stroke.move(to: CGPoint(x: 40, y: 0), at: 0, ring: Self.ring)
        stroke.move(to: CGPoint(x: 70, y: 0), at: 0, ring: Self.ring)
        // The last delta alone is 625 pt/s before smoothing. The full interval is a fast flick.
        stroke.move(to: CGPoint(x: 95, y: 0), at: 0.04, ring: Self.ring)
        #expect(!stroke.isPointing(at: 0.08, ring: Self.ring))
    }

    @Test(arguments: [1.0, 2, 3], [60.0, 120, 1000])
    func restingJitterKeepsTheFlickDirection(amplitude: Double, rate: Double) {
        let origin = CGPoint(x: 500, y: 450)
        var stroke = RingStroke(origin: origin, at: 0)
        for sample in 1...Int(0.20 * rate) {
            let time = Double(sample) / rate
            let position = 300 * Self.flickProgress(time / 0.20)
            stroke.move(to: CGPoint(x: origin.x + position, y: origin.y), at: time, ring: Self.ring)
        }
        let display = Self.display()
        let engine = SelectionEngine(ring: Self.ring)
        for elapsed in [0.080, 0.120, 0.200] {
            var resting = stroke
            for sample in 1...Int(elapsed * rate) {
                let time = 0.20 + Double(sample) / rate
                let angle = Double(sample) * 2.8
                resting.move(to: CGPoint(x: origin.x + 300 + amplitude * cos(angle), y: origin.y + amplitude * sin(angle)),
                             at: time, ring: Self.ring)
            }
            let selection = engine.select(stroke: resting, cursor: resting.cursor, displays: [display], anchor: nil, at: 0.20 + elapsed)
            #expect(selection == .wedge(index: 2, action: .rightHalf))
        }
    }

    @Test(arguments: [0, 2, 4, 6], [0.180, 0.220, 0.240])
    func aQuickOppositeFlickPicksTheNewDirection(wedge: Int, duration: Double) {
        let origin = CGPoint(x: 700, y: 450)
        var stroke = RingStroke(origin: origin, at: 0)
        let axis: CGPoint = switch wedge {
        case 0: CGPoint(x: 0, y: 1)
        case 2: CGPoint(x: 1, y: 0)
        case 4: CGPoint(x: 0, y: -1)
        default: CGPoint(x: -1, y: 0)
        }
        func move(_ offset: Double, at time: Double) {
            stroke.move(to: CGPoint(x: origin.x + axis.x * offset, y: origin.y + axis.y * offset), at: time, ring: Self.ring)
        }
        for i in 1...24 { move(-300 * Self.flickProgress(Double(i) / 24), at: Double(i) / 120) }
        let steps = Int((duration * 120).rounded())
        for i in 1...steps {
            let progress = Double(i) / Double(steps)
            move(-300 + 600 * Self.flickProgress(progress), at: 0.25 + progress * duration)
        }
        let result = SelectionEngine(ring: Self.ring).select(
            stroke: stroke, cursor: stroke.cursor, displays: [Self.display()], anchor: nil, at: 0.26 + duration
        )
        #expect(result == .wedge(index: wedge, action: Self.ring.wedges[wedge]))
    }

    private static func flickProgress(_ u: Double) -> Double {
        u * u * u * (10 - 15 * u + 6 * u * u)
    }

    @Test(arguments: [350.0, 405.0])
    func slowMotionMustStayBelow400PointsPerSecondFor45Milliseconds(speed: Double) {
        #expect(RingStroke.slowSpeed == 400)
        #expect(RingStroke.slowTime == 0.045)
        var flick = RingStroke(origin: .zero, at: 0)
        flick.move(to: CGPoint(x: 180, y: 0), at: 0.10, ring: Self.ring)
        for time in [0.25, 0.290, 0.294] {
            flick.move(to: CGPoint(x: 180 + (time - 0.10) * speed, y: 0), at: time, ring: Self.ring)
        }
        #expect(!flick.isPointing(at: 0.294, ring: Self.ring))
        flick.move(to: CGPoint(x: 180 + 0.196 * speed, y: 0), at: 0.296, ring: Self.ring)
        #expect(flick.isPointing(at: 0.296, ring: Self.ring) == (speed == 350))
    }

    @Test func customThresholdAndDisabledModesRetainTheirSelectionRules() {
        let display = Self.display()
        let origin = CGPoint(x: 200, y: 450)
        var ring = Self.ring
        ring.flickDistance = 150
        let slow = Self.stroke(origin: origin, speed: 600, rate: .trackpad, ring: ring)
        #expect(!slow.isPointing(at: 1, ring: ring))
        ring.directions = false
        #expect(slow.isPointing(at: 0.20, ring: ring))
        ring.pointing = false
        let bothOff = SelectionEngine(ring: ring).select(
            stroke: slow, cursor: slow.cursor, displays: [display], anchor: nil, at: 0.20
        )
        #expect(bothOff == .none)
        ring.directions = true
        let long = Self.stroke(origin: origin, speed: 1000, rate: .trackpad, ring: ring)
        let noPointing = SelectionEngine(ring: ring).select(
            stroke: long, cursor: long.cursor, displays: [display], anchor: nil, at: 1
        )
        #expect(noPointing == .wedge(index: 2, action: ring.wedges[2]))
    }

    @Test func pointingThroughAnOuterEdgeKeepsTheEdgeColumn() {
        let display = Self.display()
        let origin = CGPoint(x: 1200, y: 450)
        let edge = CGPoint(x: 1440, y: 450)
        var pointer = GesturePointer(origin: origin)
        var stroke = RingStroke(origin: origin, at: 0)
        let engine = SelectionEngine(ring: Self.ring)
        for step in 1...12 {
            let physical = CGPoint(x: origin.x + CGFloat(step) * 20, y: edge.y)
            let virtual = pointer.move(to: physical, delta: CGSize(width: 20, height: 0), bounds: display.frame)
            stroke.move(to: virtual, at: Double(step) * 0.04, ring: Self.ring)
        }
        #expect(stroke.isPointing(at: 0.48, ring: Self.ring))
        let overshoot = pointer.move(to: edge, delta: CGSize(width: 160, height: 0), bounds: display.frame)
        #expect(overshoot.x > edge.x)
        stroke.move(to: overshoot, at: 0.49, ring: Self.ring)
        let selected = engine.select(stroke: stroke, cursor: edge, displays: [display], anchor: nil, at: 0.49)
        #expect(selected == .span(display: display.id, span: ColumnSpan(columns: 1...1, band: .full)))
    }

    @Test func flickOutwardsFromTheEdgeUsesUnclippedMotion() {
        let display = Self.display()
        let edge = CGPoint(x: 0, y: 450)
        var pointer = GesturePointer(origin: edge)
        var stroke = RingStroke(origin: edge, at: 0)
        let engine = SelectionEngine(ring: Self.ring)
        let virtual = pointer.move(to: edge, delta: CGSize(width: -120, height: 0), bounds: display.frame)
        stroke.move(to: virtual, at: 0.035, ring: Self.ring)
        #expect(engine.select(stroke: stroke, cursor: edge, displays: [display], anchor: nil, at: 0.040)
            == .wedge(index: 6, action: Self.ring.wedges[6]))
        #expect(engine.select(stroke: stroke, cursor: edge, displays: [display], anchor: nil, at: 0.30)
            == .span(display: display.id, span: ColumnSpan(columns: 0...0, band: .full)))
    }

    @Test func scrollingOnlyChangesTheDraftUntilApplyAndReversingDoesNotCreateAnOverride() {
        let display = Self.display()
        let portrait = DisplayContext(id: DisplayID(vendor: 4, model: 5, serial: 6, uuid: nil),
                                      visibleFrame: CGRect(x: 1440, y: 0, width: 920, height: 1800),
                                      range: ColumnRange(minCols: 2, maxCols: 4, defaultCols: 3, maxRows: 2, isPortrait: true),
                                      profile: .init(columns: 3))
        let saved = [display.id.storageKey: DisplayProfile(columns: 2, gap: 20)]
        var session = RingColumnDraft(displays: [display, portrait])
        let clamped = session.step(10, on: display.id)
        #expect(clamped)
        #expect(session.displays[0].profile.columns == 4)
        let engine = SelectionEngine(ring: Self.ring)
        let gridAnchor = engine.anchor(at: CGPoint(x: 1000, y: 450), displays: session.displays)
        #expect(gridAnchor?.column == 2)
        #expect(engine.anchor(at: CGPoint(x: 1000, y: 450), displays: [display])?.column == 1)
        let rowChanged = session.step(-1, on: portrait.id)
        #expect(rowChanged)
        #expect(session.displays[1].profile.columns == 2)
        #expect(saved[display.id.storageKey]?.columns == 2)
        #expect(saved[portrait.id.storageKey] == nil)
        #expect(session.changedDisplays == [display.id.storageKey, portrait.id.storageKey])
        let committed = session.applying(to: saved)
        #expect(committed[display.id.storageKey]?.columns == 4)
        #expect(committed[display.id.storageKey]?.gap == 20)
        #expect(committed[portrait.id.storageKey]?.columns == 2)
        let rowRestored = session.step(1, on: portrait.id)
        #expect(rowRestored)
        #expect(session.applying(to: saved)[portrait.id.storageKey] == nil)
        let nextAfterCancel = RingColumnDraft(displays: [display, portrait])
        #expect(nextAfterCancel.displays.map(\.profile.columns) == [2, 3])
        #expect(nextAfterCancel.changedDisplays.isEmpty)
    }
}
