import CoreGraphics
import Testing
@testable import TesseraCore

/// Where neighbours are previewed. That a real snap writes these frames is checked in `verify-snap-preview.swift`.
struct SnapSurroundingsTests {
    typealias Group = SnapSurroundings.Group
    typealias Neighbour = SnapSurroundings.Neighbour

    private static func display(_ serial: UInt32 = 1, x: CGFloat = 0, width: CGFloat = 1600, height: CGFloat = 1000,
                                gap: Double = 0) -> DisplayContext {
        let size = CGSize(width: width, height: height)
        var profile = DisplayProfile(columns: 2, gap: gap)
        profile.padding = 0
        profile.groupLayout = GroupLayoutSettings(minimumTileWidth: 400, minimumTileHeight: 300)
        return DisplayContext(id: DisplayID(vendor: 1, model: 1, serial: serial, uuid: nil),
                              visibleFrame: CGRect(origin: CGPoint(x: x, y: 0), size: size),
                              range: ColumnRange(minCols: 1, maxCols: 4, defaultCols: 2, maxRows: 2, isPortrait: height > width),
                              profile: profile)
    }

    private static func around(_ current: CGRect, _ groups: [(DisplayContext, Group)],
                               limits: WindowSizeLimits = WindowSizeLimits()) -> SnapSurroundings {
        var result = SnapSurroundings(current: current, limits: limits)
        for (display, group) in groups { result.groups[display.id.storageKey] = group }
        return result
    }

    /// A neighbour that has been small before, so its size is no doubt.
    private static func shrunk(_ frame: CGRect) -> Neighbour {
        var limits = WindowSizeLimits()
        limits.saw(CGSize(width: 300, height: 200))
        return Neighbour(frame: frame, limits: limits)
    }

    private static func refusing(under width: CGFloat) -> WindowSizeLimits {
        var limits = WindowSizeLimits()
        limits.learn(asked: CGSize(width: width - 100, height: 500), landed: CGSize(width: width, height: 500), shortfall: 32)
        return limits
    }

    private let left = CGRect(x: 0, y: 0, width: 800, height: 1000)
    private let right = CGRect(x: 800, y: 0, width: 800, height: 1000)

    @Test func neighbourTakesTheOtherSide() {
        let display = Self.display()
        let around = Self.around(left, [(display, Group(neighbours: [Self.shrunk(right)], holdsWindow: true))])
        #expect(around.neighbourGoals(for: right, displays: [display]) == [left])
        // Wider than half: the neighbour keeps what is left.
        let wide = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        #expect(around.neighbourGoals(for: wide, displays: [display]) == [CGRect(x: 1000, y: 0, width: 600, height: 1000)])
    }

    @Test func gapIsKeptBetweenWindows() throws {
        let display = Self.display(gap: 10)
        let start = GridGeometry.frame(for: .leftHalf, display: display, current: .zero)
        let target = CGRect(x: start.minX, y: start.minY, width: start.width + 200, height: start.height)
        let beside = GridGeometry.frame(for: .rightHalf, display: display, current: .zero)
        let around = Self.around(start, [(display, Group(neighbours: [Self.shrunk(beside)], holdsWindow: true))])
        let goal = try #require(around.neighbourGoals(for: target, displays: [display]).first)
        #expect(abs(goal.minX - target.maxX - 10) < 1 && abs(goal.maxX - beside.maxX) < 1)
    }

    @Test func nothingIsShownWhenNobodyMoves() {
        let display = Self.display()
        let around = Self.around(left, [(display, Group(neighbours: [Self.shrunk(right)], holdsWindow: true))])
        #expect(around.neighbourGoals(for: left, displays: [display]).isEmpty, "a neighbour already in place isn't outlined")
        #expect(around.neighbourGoals(for: display.visibleFrame, displays: [display]).isEmpty, "Maximise leaves neighbours alone")
        #expect(around.neighbourGoals(for: CGRect(x: 400, y: 200, width: 800, height: 600), displays: [display]).isEmpty,
                "Centre leaves neighbours alone")
        #expect(Self.around(left, [(display, Group())]).neighbourGoals(for: right, displays: [display]).isEmpty)
    }

    @Test func nothingIsShownWhenUnsure() {
        let display = Self.display()
        func goals(_ groups: [(DisplayContext, Group)], limits: WindowSizeLimits = WindowSizeLimits()) -> [CGRect] {
            Self.around(left, groups, limits: limits).neighbourGoals(for: right, displays: [display])
        }
        #expect(goals([]).isEmpty, "not read yet")
        #expect(goals([(display, Group(neighbours: [Self.shrunk(right)], isCertain: false))]).isEmpty, "a window unread")
        let stubborn = Neighbour(frame: right, limits: Self.refusing(under: 900))
        #expect(goals([(display, Group(neighbours: [stubborn]))]).isEmpty, "the neighbour refuses that size")
        #expect(goals([(display, Group(neighbours: [Self.shrunk(right)]))], limits: Self.refusing(under: 900)).isEmpty,
                "the snapped window refuses its own size, so its neighbour lands elsewhere")
        #expect(!goals([(display, Group(neighbours: [Neighbour(frame: right, limits: Self.refusing(under: 700))]))]).isEmpty)
    }

    /// The snap puts every neighbour back if one doesn't fit, so one doubt hides them all.
    @Test func oneDoubtHidesEveryNeighbour() {
        let display = Self.display(width: 2400)
        let thirds = (0..<3).map { CGRect(x: CGFloat($0) * 800, y: 0, width: 800, height: 1000) }
        func goals(_ limits: WindowSizeLimits) -> [CGRect] {
            Self.around(thirds[0], [(display, Group(neighbours: [Self.shrunk(thirds[1]), Neighbour(frame: thirds[2], limits: limits)],
                                                    holdsWindow: true))])
                .neighbourGoals(for: CGRect(x: 0, y: 0, width: 1200, height: 1000), displays: [display])
        }
        #expect(goals(Self.shrunk(thirds[2]).limits) == [CGRect(x: 1200, y: 0, width: 600, height: 1000), CGRect(x: 1800, y: 0, width: 600, height: 1000)])
        #expect(goals(Self.refusing(under: 700)).isEmpty)
    }

    @Test func aSpaceTooSmallShowsNothing() {
        let display = Self.display()
        let around = Self.around(left, [(display, Group(neighbours: [Self.shrunk(right)], holdsWindow: true))])
        let goals = around.neighbourGoals(for: CGRect(x: 0, y: 0, width: 1300, height: 1000), displays: [display])
        #expect(goals.allSatisfy { $0.width >= 398 && $0.height >= 298 })
    }

    @Test func portraitNeighbourMakesRoomBelow() {
        let display = Self.display(width: 1000, height: 1600)
        let top = CGRect(x: 0, y: 800, width: 1000, height: 800), bottom = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let around = Self.around(top, [(display, Group(neighbours: [Self.shrunk(bottom)], holdsWindow: true))])
        #expect(around.neighbourGoals(for: bottom, displays: [display]) == [top])
        #expect(around.neighbourGoals(for: CGRect(x: 0, y: 600, width: 1000, height: 1000), displays: [display])
            == [CGRect(x: 0, y: 0, width: 1000, height: 600)])
    }

    @Test func movingToAnotherDisplayPreviewsBoth() {
        let first = Self.display(1), second = Self.display(2, x: 1600)
        let there = second.visibleFrame
        let goal = CGRect(x: 1600, y: 0, width: 800, height: 1000)
        let source = Group(neighbours: [Self.shrunk(right)], holdsWindow: true)
        let destination = Group(neighbours: [Self.shrunk(there)], isLoose: true)
        #expect(Self.around(left, [(first, source), (second, destination)]).neighbourGoals(for: goal, displays: [first, second])
            == [CGRect(x: 2400, y: 0, width: 800, height: 1000), first.visibleFrame])
        // Not yet read, or not certain, on the display it leaves.
        #expect(Self.around(left, [(second, destination)]).neighbourGoals(for: goal, displays: [first, second]).isEmpty)
        let unsure = Group(neighbours: [Self.shrunk(right)], holdsWindow: true, isCertain: false)
        #expect(Self.around(left, [(first, unsure), (second, destination)]).neighbourGoals(for: goal, displays: [first, second]).isEmpty)
        // Windows it isn't tiled with stay, whatever they answered.
        let loose = Group(neighbours: [Self.shrunk(right)], isLoose: true, isCertain: false)
        #expect(Self.around(left, [(first, loose), (second, destination)]).neighbourGoals(for: goal, displays: [first, second])
            == [CGRect(x: 2400, y: 0, width: 800, height: 1000)])
    }

    @Test func sendingToAnEmptyDisplayStillPreviewsTheSourceFill() {
        let first = Self.display(1), second = Self.display(2, x: 1600)
        let goal = CGRect(x: 1600, y: 0, width: 800, height: 1000)
        let source = Group(neighbours: [Self.shrunk(right)], holdsWindow: true)
        let around = Self.around(left, [(first, source), (second, Group(isLoose: true))])
        #expect(around.neighbourGoals(for: goal, displays: [first, second]) == [first.visibleFrame])
        #expect(around.neighbourGoals(for: second.visibleFrame, displays: [first, second]).isEmpty)
        let uncertain = Self.around(left, [(first, source), (second, Group(isCertain: false))])
        #expect(uncertain.neighbourGoals(for: goal, displays: [first, second]).isEmpty)
    }

    @Test func sizeLimitsAreLearntAndForgotten() {
        var limits = WindowSizeLimits()
        #expect(limits.allow(CGSize(width: 1, height: 9000)))
        limits.learn(asked: CGSize(width: 400, height: 500), landed: CGSize(width: 600, height: 490), shortfall: 32)
        #expect(!limits.allow(CGSize(width: 500, height: 500)) && limits.allow(CGSize(width: 600, height: 100)))
        // It took less than its minimum since, so that minimum no longer holds.
        limits.learn(asked: CGSize(width: 450, height: 500), landed: CGSize(width: 450, height: 500), shortfall: 32)
        #expect(limits.allow(CGSize(width: 1, height: 9000)))
        // A window that won't grow, as System Settings won't.
        limits.learn(asked: CGSize(width: 1200, height: 500), landed: CGSize(width: 700, height: 500), shortfall: 32)
        #expect(!limits.allow(CGSize(width: 1200, height: 500)) && limits.allow(CGSize(width: 700, height: 900)))
    }

    /// Each direction needs one reason to believe the size: not shrinking, been that small, or a size ordinary apps take.
    @Test func aShrinkIsExpectedOnlyWithAReason() {
        let now = CGSize(width: 1600, height: 1000)
        var limits = WindowSizeLimits()
        #expect(limits.expects(CGSize(width: 1600, height: 1000), from: now) && limits.expects(CGSize(width: 2000, height: 1200), from: now))
        #expect(limits.expects(CGSize(width: 640, height: 400), from: now), "ordinary apps take it")
        #expect(!limits.expects(CGSize(width: 630, height: 1000), from: now) && !limits.expects(CGSize(width: 1600, height: 390), from: now))
        #expect(limits.expects(CGSize(width: 500, height: 300), from: CGSize(width: 500, height: 300)), "it is already that small")
        limits.learn(asked: CGSize(width: 500, height: 1000), landed: CGSize(width: 500, height: 1000), shortfall: 32)
        #expect(limits.expects(CGSize(width: 500, height: 1000), from: now) && !limits.expects(CGSize(width: 490, height: 1000), from: now))
        #expect(!limits.expects(CGSize(width: 500, height: 390), from: now), "known in one direction only")
        // A refusal wins over a size it took before, and over an ordinary one.
        limits.learn(asked: CGSize(width: 950, height: 1000), landed: CGSize(width: 1200, height: 1000), shortfall: 32)
        #expect(!limits.expects(CGSize(width: 950, height: 1000), from: now) && !limits.expects(CGSize(width: 500, height: 1000), from: now))
        #expect(limits.expects(CGSize(width: 1200, height: 1000), from: now))
        #expect(!limits.refusals.expects(CGSize(width: 1100, height: 1000), from: now) && limits.refusals.smallest.width == .infinity)
    }

    @Test func aFirstShrinkBelowAnOrdinarySizeShowsNothing() {
        let display = Self.display()
        let wide = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        func goals(_ neighbour: Neighbour) -> [CGRect] {
            Self.around(left, [(display, Group(neighbours: [neighbour], holdsWindow: true))]).neighbourGoals(for: wide, displays: [display])
        }
        #expect(goals(Neighbour(frame: right)).isEmpty)
        #expect(goals(Self.shrunk(right)) == [CGRect(x: 1000, y: 0, width: 600, height: 1000)])
    }

    @Test func aLaptopShowsAFirstHalfButNotAFirstThird() {
        let display = Self.display(width: 1512, height: 950)
        func goals(_ width: CGFloat, _ neighbour: Neighbour) -> [CGRect] {
            Self.around(display.visibleFrame, [(display, Group(neighbours: [neighbour], isLoose: true))])
                .neighbourGoals(for: CGRect(x: 0, y: 0, width: width, height: 950), displays: [display])
        }
        let full = Neighbour(frame: display.visibleFrame), third = CGRect(x: 1008, y: 0, width: 504, height: 950)
        #expect(goals(756, full) == [CGRect(x: 756, y: 0, width: 756, height: 950)])
        #expect(goals(1008, full).isEmpty)
        #expect(goals(1008, Self.shrunk(full.frame)) == [third], "shown once it has been that small")
    }
}
