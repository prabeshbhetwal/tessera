import CoreGraphics
import Testing
@testable import TesseraCore

@Suite struct GesturePointerTests {
    private let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private var display: DisplayContext {
        DisplayContext(id: DisplayID(vendor: 1, model: 2, serial: 3, uuid: nil), visibleFrame: bounds,
                       range: ColumnRange(minCols: 2, maxCols: 4, defaultCols: 3, maxRows: 2, isPortrait: false),
                       profile: DisplayProfile(columns: 3, gap: 0, padding: 0))
    }
    @Test func clippedMovementStillReachesTheLeftDirection() {
        var pointer = GesturePointer(origin: CGPoint(x: 0,y: 450))
        let point = pointer.move(to: CGPoint(x: 0,y: 450), delta: CGSize(width: -50,height: 0), bounds: bounds)
        var ring = RingSettings.default
        ring.pointing = false
        #expect(SelectionEngine(ring: ring).select(origin: CGPoint(x: 0,y: 450), cursor: point, displays: [], anchor: nil) == .wedge(index: 6, action: ring.wedges[6]))
    }
    @Test func returningPhysicalMotionCanCancelAtAnEdge() {
        var pointer = GesturePointer(origin: CGPoint(x: 0,y: 450))
        _ = pointer.move(to: CGPoint(x: 0,y: 450), delta: CGSize(width: -50,height: 0), bounds: bounds)
        #expect(pointer.move(to: CGPoint(x: 50,y: 450), delta: CGSize(width: 50,height: 0), bounds: bounds) == CGPoint(x: 0,y: 450))
    }
    @Test func correctedOffscreenTravelDoesNotInventAGridCell() {
        let origin = CGPoint(x: bounds.minX, y: bounds.midY)
        var pointer = GesturePointer(origin: origin)
        let motion = CGSize(width: -(RingSettings.default.flickDistance + 20), height: 0)
        let cursor = pointer.move(to: origin, delta: motion, bounds: bounds)
        var ring = RingSettings.default
        let engine = SelectionEngine(ring: ring)
        #expect(engine.select(origin: origin, cursor: cursor, displays: [display], anchor: nil, edgeDirections: true)
                == .wedge(index: 6, action: ring.wedges[6]))
        #expect(engine.anchor(at: pointer.translated(origin), displays: [display]) == nil)
        ring.directions = false
        #expect(SelectionEngine(ring: ring).select(origin: origin, cursor: cursor, displays: [display], anchor: nil, edgeDirections: true) == .none)
    }

    @Test func gridSpanStartsInTheCellShownByTheClippedPointer() {
        let origin = CGPoint(x: bounds.minX, y: bounds.midY)
        var pointer = GesturePointer(origin: origin)
        _ = pointer.move(to: origin, delta: CGSize(width: -60, height: 0), bounds: bounds)
        let rawClick = CGPoint(x: 500, y: bounds.midY)
        let cursor = pointer.move(to: rawClick, delta: CGSize(width: 500, height: 0), bounds: bounds)
        let engine = SelectionEngine(ring: .default)
        let anchor = engine.anchor(at: pointer.translated(rawClick), displays: [display])
        #expect(anchor?.column == 0)
        #expect(engine.anchor(at: rawClick, displays: [display])?.column == 1)
        #expect(engine.select(origin: origin, cursor: cursor, displays: [display], anchor: nil)
                == .span(display: display.id, span: ColumnSpan(columns: 0...0, band: .full)))
        let last = CGPoint(x: 1040, y: bounds.midY)
        let moved = pointer.move(to: last, delta: CGSize(width: 540, height: 0), bounds: bounds)
        #expect(engine.select(origin: origin, cursor: moved, displays: [display], anchor: anchor, pointing: true)
                == .span(display: display.id, span: ColumnSpan(columns: 0...2, band: .full)))
    }

    @Test func overshootUnwindsAfterReentryWithoutSnapping() {
        let origin = CGPoint(x: 0, y: 450)
        var pointer = GesturePointer(origin: origin)
        _ = pointer.move(to: origin, delta: CGSize(width: -50, height: 0), bounds: bounds)
        let reentry = pointer.move(to: CGPoint(x: 50, y: 450), delta: CGSize(width: 50, height: 0), bounds: bounds)
        let next = pointer.move(to: CGPoint(x: 70, y: 450), delta: CGSize(width: 20, height: 0), bounds: bounds)
        let recovered = pointer.move(to: CGPoint(x: 150, y: 450), delta: CGSize(width: 80, height: 0), bounds: bounds)
        #expect(reentry.x == 0)
        #expect(next.x == 30)
        #expect(recovered.x == 150)
    }

    @Test func ordinaryMotionIsUnchanged() {
        var pointer = GesturePointer(origin: CGPoint(x: 400,y: 450))
        #expect(pointer.move(to: CGPoint(x: 460,y: 470), delta: CGSize(width: 30,height: 10), bounds: bounds) == CGPoint(x: 460,y: 470))
    }
}
