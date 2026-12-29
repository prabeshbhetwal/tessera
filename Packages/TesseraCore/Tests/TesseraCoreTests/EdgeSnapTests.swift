import CoreGraphics
import Testing
@testable import TesseraCore

/// Two displays side by side, the right one shorter, with a menu bar on the left one.
enum DragFixture {
    static func display(_ serial: UInt32, _ frame: CGRect, menuBar: CGFloat = 0) -> DisplayContext {
        var visible = frame
        visible.size.height -= menuBar
        return DisplayContext(id: DisplayID(vendor: 1, model: 1, serial: serial, uuid: nil), frame: frame, visibleFrame: visible,
                              range: ColumnRange(minCols: 1, maxCols: 4, defaultCols: 2, maxRows: 2, isPortrait: false),
                              profile: DisplayProfile(columns: 2))
    }

    static let left = display(1, CGRect(x: 0, y: 0, width: 1920, height: 1200), menuBar: 30)
    static let right = display(2, CGRect(x: 1920, y: 0, width: 1600, height: 900))
    static let both = [left, right]

    static var on: DragSnapSettings {
        var settings = DragSnapSettings()
        settings.enabled = true
        return settings
    }
}

@Suite struct EdgeSnapTests {
    private func action(_ x: CGFloat, _ y: CGFloat, on displays: [DisplayContext] = [DragFixture.left],
                        _ settings: DragSnapSettings = DragFixture.on, system: SystemTiling = .off) -> WindowAction? {
        EdgeSnap.target(at: CGPoint(x: x, y: y), on: displays, settings: settings, system: system)?.action
    }

    @Test func edgesAndCornersChooseTheirLayouts() {
        #expect(action(0, 600) == .leftHalf)
        // The last column and the first row of pixels, as the event tap reports them.
        #expect(action(1919, 600) == .rightHalf)
        #expect(action(960, 1200) == .maximize)
        #expect(action(0, 1190) == .topLeftQuarter && action(30, 1200) == .topLeftQuarter)
        #expect(action(1919, 1190) == .topRightQuarter)
        #expect(action(1, 40) == .bottomLeftQuarter && action(1880, 1) == .bottomRightQuarter)
    }

    @Test func nothingHappensAwayFromTheEdges() {
        #expect(action(960, 600) == nil)
        #expect(action(20, 600) == nil)
        #expect(action(960, 1) == nil, "The bottom edge has no layout of its own")
        #expect(action(-50, 600) == nil, "Off every display")
    }

    @Test func offDoesNothingAnywhere() {
        for point in [CGPoint(x: 0, y: 600), CGPoint(x: 0, y: 1200), CGPoint(x: 960, y: 1200)] {
            #expect(EdgeSnap.target(at: point, on: [DragFixture.left], settings: DragSnapSettings()) == nil)
        }
    }

    @Test func eachPlaceCanBeSwitchedOff() {
        var settings = DragFixture.on
        settings.corners = false
        #expect(action(0, 1190, settings) == .leftHalf, "Without corners, they belong to the side")
        settings.sides = false
        #expect(action(0, 600, settings) == nil && action(960, 1200, settings) == .maximize)
        settings.top = false
        #expect(action(960, 1200, settings) == nil)
    }

    private func action(_ x: CGFloat, _ y: CGFloat, _ settings: DragSnapSettings) -> WindowAction? {
        action(x, y, on: [DragFixture.left], settings)
    }

    @Test func onlyEdgesBetweenDisplaysAreShared() {
        func shared(_ x: CGFloat, _ y: CGFloat) -> Bool? {
            EdgeSnap.target(at: CGPoint(x: x, y: y), on: DragFixture.both, settings: DragFixture.on)?.isShared
        }
        #expect(shared(1915, 600) == true && shared(1925, 600) == true)
        #expect(shared(0, 600) == false && shared(3519, 600) == false)
        // The right display ends at 900, so above it the left one's edge is an outer edge.
        #expect(shared(1919, 1000) == false)
        // In a corner, either edge being shared is enough.
        #expect(shared(1900, 1) == true)
    }

    @Test func leavesToMacOSWhatMacOSDoes() {
        let all = SystemTiling(sides: true, top: true, option: true)
        for (x, y) in [(0.0, 600.0), (1919, 600), (0, 1190), (960, 1200), (5, 5)] { #expect(action(x, y, system: all) == nil) }
        #expect(action(960, 1200, system: SystemTiling(sides: true)) == .maximize)
        #expect(action(0, 600, system: SystemTiling(top: true)) == .leftHalf)
        // The menu bar's whole height is macOS's, not only its last points.
        #expect(EdgeSnap.systemActs(at: CGPoint(x: 960, y: 1175), on: [DragFixture.left], system: all))
        #expect(!EdgeSnap.systemActs(at: CGPoint(x: 960, y: 600), on: [DragFixture.left], system: all))
        #expect(!EdgeSnap.systemActs(at: CGPoint(x: 0, y: 600), on: [DragFixture.left], system: .off))
    }
}

@Suite struct SwapBoardTests {
    private static let usable = CGRect(x: 0, y: 0, width: 1000, height: 600)
    private static let wide = CGRect(x: 0, y: 0, width: 600, height: 600), narrow = CGRect(x: 600, y: 0, width: 400, height: 600)

    private func makeBoard(_ slots: [CGRect], _ sightings: [SwapBoard.Sighting] = [], reserved: [CGRect] = [], isSaved: Bool = false) -> SwapBoard? {
        SwapBoard(slots: slots, sightings: sightings, reserved: reserved, isSaved: isSaved, usable: Self.usable, gap: 0)
    }

    @Test func windowsTradeWholePlaces() throws {
        let found = try #require(makeBoard([Self.wide, Self.narrow]))
        #expect(found.trading(with: 1) == [Self.narrow, Self.wide])
        #expect(found.trading(with: 5) == found.slots)
    }

    @Test func theRestOfTheGroupStays() throws {
        let thirds = (0..<3).map { CGRect(x: CGFloat($0) * 1000 / 3, y: 0, width: 1000 / 3, height: 600) }
        let found = try #require(makeBoard(thirds))
        #expect(found.trading(with: 2) == [thirds[2], thirds[1], thirds[0]])
    }

    @Test func looseWindowsAreNoGroup() {
        let small = [CGRect(x: 0, y: 0, width: 300, height: 300), CGRect(x: 500, y: 200, width: 300, height: 300)]
        #expect(makeBoard(small) == nil)
        #expect(makeBoard([Self.usable]) == nil, "One window has nothing to trade with")
        #expect(makeBoard(small, isSaved: true) != nil, "A saved split may leave gaps")
        #expect(makeBoard([Self.narrow, CGRect(x: 0, y: 0, width: 300, height: 600)], reserved: [CGRect(x: 300, y: 0, width: 300, height: 600)]) != nil,
                "Space kept for a minimised window counts")
    }

    @Test func onlyTheFrontWindowUnderThePointerCounts() throws {
        let floating = CGRect(x: 700, y: 100, width: 200, height: 200)
        let found = try #require(makeBoard([Self.wide, Self.narrow], [.init(frame: floating, slot: nil), .init(frame: Self.narrow, slot: 1)]))
        #expect(found.slot(at: CGPoint(x: 650, y: 300)) == 1)
        #expect(found.slot(at: CGPoint(x: 750, y: 150)) == nil, "Another window covers the tile there")
        #expect(found.slot(at: CGPoint(x: 100, y: 300)) == nil, "Its own place is no swap")
    }

    @Test func aSmallerTileLowersTheFloor() throws {
        let found = try #require(makeBoard([Self.wide, Self.narrow]))
        let floor = found.minimumTileSize(CGSize(width: 640, height: 400))
        #expect(floor == CGSize(width: 400, height: 400))
    }
}
