import CoreGraphics
import Testing
@testable import TesseraCore

@Suite struct GroupTilingTests {
    private static let notebook = display(
        CGRect(x: -1513, y: 90, width: 1513, height: 851),
        profile: DisplayProfile(columns: 2, gap: 10, padding: 12), ringLimit: 2)

    @Test func learnedLayoutsRespectCurrentLaneAndMinimumLimits() {
        let bounds = CGRect(x: 0, y: 0, width: 2400, height: 1800)
        let display = Self.display(bounds, profile: DisplayProfile(columns: 3, gap: 0, padding: 0,
            groupLayout: .init(maximumColumns: 2, maximumRows: 2)))
        let columns = (0..<3).map { CGRect(x: $0 * 800, y: 0, width: 800, height: 1800) }
        let rows = (0..<3).map { CGRect(x: 0, y: $0 * 600, width: 2400, height: 600) }
        let mixed = [CGRect(x: 0, y: 0, width: 1200, height: 1800),
                     CGRect(x: 1200, y: 0, width: 1200, height: 900),
                     CGRect(x: 1200, y: 900, width: 1200, height: 900)]
        #expect(!GroupTiling.acceptsLearnedFrames(columns, on: display))
        #expect(!GroupTiling.acceptsLearnedFrames(rows, on: display))
        #expect(GroupTiling.acceptsLearnedFrames(mixed, on: display))
        let belowMinimum = [CGRect(x: 0, y: 0, width: 100, height: 1800),
                            CGRect(x: 100, y: 0, width: 2300, height: 1800)]
        #expect(!GroupTiling.acceptsLearnedFrames(belowMinimum, on: display))
    }

    @Test func aSavedSplitMayBeNarrowerThanTheMinimumTile() {
        let display = Self.notebook
        let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
        func split(_ width: CGFloat) -> [CGRect] {
            [CGRect(x: usable.minX, y: usable.minY, width: width, height: usable.height),
             CGRect(x: usable.minX + width + 10, y: usable.minY, width: usable.width - width - 10, height: usable.height)]
        }
        #expect(!GroupTiling.preservesMinimumTileSize(split(400), on: display))
        #expect(GroupTiling.acceptsLearnedFrames(split(400), on: display))
        #expect(!GroupTiling.acceptsLearnedFrames(split(100), on: display))
        let outside = split(400).map { $0.offsetBy(dx: -40, dy: 0) }
        #expect(!GroupTiling.acceptsLearnedFrames(outside, on: display))
        var overlapping = split(400)
        overlapping[1].origin.x -= 100
        #expect(!GroupTiling.acceptsLearnedFrames(overlapping, on: display))
        #expect(!GroupTiling.acceptsLearnedFrames([], on: display))
    }

    @Test func notebookKeepsTheStandardTwoHalves() throws {
        let display = Self.notebook
        let halves = [action(.rightHalf, on: display), action(.leftHalf, on: display)]
        let plan = try #require(GroupTiling.plan(for: halves.map(rounded), display: display))
        #expect(plan.frames == halves)
        #expect(dimensions(plan) == [2, 1])
        #expect(!plan.isGrid && !plan.usesFullHeightSide)
    }

    @Test func notebookKeepsEitherThreeWindowOrientationAfterRounding() throws {
        let display = Self.notebook
        let layouts: [[WindowAction]] = [[.bottomLeftQuarter, .rightHalf, .topLeftQuarter],
                                         [.topRightQuarter, .bottomRightQuarter, .leftHalf]]
        for actions in layouts {
            let expected = actions.map { action($0, on: display) }
            let plan = try #require(GroupTiling.plan(for: expected.map(rounded), display: display))
            #expect(plan.frames == expected)
            #expect(dimensions(plan) == [2, 2])
            #expect(plan.isGrid && plan.usesFullHeightSide)
        }
    }

    @Test func fixedFullHeightSideWinsOverTheCurrentLocation() throws {
        let sides: [(GroupLayoutSide, WindowAction, WindowAction)] =
            [(.left, .leftHalf, .rightHalf), (.right, .rightHalf, .leftHalf)]
        for (side, half, incompatibleHalf) in sides {
            let display = Self.display(
                Self.notebook.visibleFrame,
                profile: DisplayProfile(columns: 2, gap: 10, padding: 12, groupLayout: .init(fullHeightSide: side)))
            let original = Array(repeating: action(incompatibleHalf, on: display), count: 3)
            let plan = try #require(GroupTiling.plan(for: original, display: display))
            #expect(plan.frames.contains(action(half, on: display)))
            #expect(!plan.frames.contains(action(incompatibleHalf, on: display)))
            #expect(plan.usesFullHeightSide)
        }
    }

    @Test func notebookUsesThreeEqualCellsOrFourQuarters() throws {
        let display = Self.notebook
        let expected = [
            CGRect(x: -751.5, y: 102, width: 739.5, height: 408.5),
            CGRect(x: -1501, y: 520.5, width: 739.5, height: 408.5),
            CGRect(x: -751.5, y: 520.5, width: 739.5, height: 408.5),
            CGRect(x: -1501, y: 102, width: 739.5, height: 408.5),
        ]
        let three = Array(expected.prefix(3))
        let even = try #require(GroupTiling.plan(for: three.map(rounded), display: display, evenly: true))
        #expect(even.frames == three && even.isGrid && !even.usesFullHeightSide)
        let four = try #require(GroupTiling.plan(for: expected.map(rounded), display: display))
        #expect(four.frames == expected && four.isGrid && !four.usesFullHeightSide)
        #expect(GroupTiling.capacity(on: display) == 4)
        #expect(GroupTiling.plan(for: windows(5), display: display) == nil)
    }

    @Test func overlappingWindowsGetAStableStartingOrder() throws {
        let display = Self.notebook
        let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
        let centre = CGRect(x: usable.midX - 100, y: usable.midY - 100, width: 200, height: 200)
        let four = try #require(GroupTiling.plan(for: Array(repeating: centre, count: 4), display: display))
        let order: [WindowAction] = [.topLeftQuarter, .bottomLeftQuarter, .topRightQuarter, .bottomRightQuarter]
        #expect(four.frames == order.map { action($0, on: display) })
    }

    @Test func aVacantQuarterCanGrowItsNeighbourIntoTheFullHalf() throws {
        let display = Self.notebook
        let four = try #require(GroupTiling.plan(for: windows(4), display: display))
        let before = four.frames
        let filled = SplitFill.frames(filling: before[0], frames: Array(before.dropFirst()), gap: display.profile.gap)
        #expect(filled == [action(.leftHalf, on: display), before[2], before[3]])
    }

    @Test func sixAndNineCellDisplaysUseTheSmallestFittingGrid() throws {
        let six = Self.display(CGRect(x: 0, y: 0, width: 2400, height: 1000), ringLimit: 2)
        let nine = Self.display(CGRect(x: 10, y: 20, width: 2400, height: 1300), ringLimit: 1)
        #expect(GroupTiling.capacity(on: six) == 6)
        #expect(GroupTiling.capacity(on: nine) == 9)
        for (display, count, expected) in [(six, 5, [3, 2]), (six, 6, [3, 2]),
                                           (nine, 7, [3, 3]), (nine, 8, [3, 3]), (nine, 9, [3, 3])] {
            let plan = try #require(GroupTiling.plan(for: windows(count), display: display))
            #expect(dimensions(plan) == expected)
            #expect(plan.frames.count == count)
            #expect(plan.frames.indices.allSatisfy { index in
                !plan.frames.dropFirst(index + 1).contains(plan.frames[index])
            })
            if count == 5 {
                #expect(plan.usesFullHeightSide)
                let even = try #require(GroupTiling.plan(for: windows(count), display: display, evenly: true))
                #expect(!even.usesFullHeightSide && even.frames.allSatisfy { $0.size == even.frames[0].size })
            } else {
                #expect(plan.frames.allSatisfy { $0.size == plan.frames[0].size })
            }
            let reversed = Array(plan.frames.reversed())
            #expect(GroupTiling.plan(for: reversed.map(rounded), display: display)?.frames == reversed)
        }
        #expect(GroupTiling.plan(for: windows(7), display: six) == nil)
        #expect(GroupTiling.plan(for: windows(10), display: nine) == nil)
    }

    @Test func wideDisplaysChooseRowsAndGridsIndependently() throws {
        let frame = CGRect(x: 0, y: 0, width: 3840, height: 1080)
        let automatic = Self.display(frame, profile: .init(columns: 2))
        let preferred = Self.display(frame.offsetBy(dx: 3840, dy: 0),
                                     profile: .init(columns: 7, groupLayout: .init(preference: .preferGrid)))
        let strict = Self.display(frame, profile: .init(columns: 3, groupLayout: .init(preference: .sideBySide)))
        let row = try #require(GroupTiling.plan(for: windows(4), display: automatic))
        let grid = try #require(GroupTiling.plan(for: windows(4), display: preferred))
        let pair = try #require(GroupTiling.plan(for: windows(2), display: preferred))
        #expect(dimensions(row) == [4, 1])
        #expect(dimensions(grid) == [2, 2])
        #expect(dimensions(pair) == [2, 1])
        #expect(GroupTiling.capacity(on: strict) == 5)
        #expect(GroupTiling.plan(for: windows(6), display: strict) == nil)
    }

    @Test func gridPlanOffersMultiRowFallbackWhenSingleRowIsConstrained() throws {
        let ultrawide = Self.display(CGRect(x: 0, y: 0, width: 3840, height: 1080),
                                     profile: .init(columns: 6, gap: 0, padding: 0))
        let row = try #require(GroupTiling.plan(for: windows(6), display: ultrawide))
        #expect(dimensions(row) == [6, 1] && !row.isGrid)
        let grid = try #require(GroupTiling.gridPlan(for: windows(6), display: ultrawide))
        #expect(dimensions(grid) == [3, 2] && grid.isGrid && !grid.usesFullHeightSide)
        #expect(grid.frames.allSatisfy { $0.width == 1280 && $0.height == 540 })

        let three = try #require(GroupTiling.gridPlan(for: windows(3), display: ultrawide))
        #expect(dimensions(three) == [2, 2] && three.isGrid && three.usesFullHeightSide)
        #expect(GroupTiling.gridPlan(for: windows(2), display: ultrawide) == nil)

        let sideBySide = Self.display(ultrawide.visibleFrame,
                                      profile: .init(columns: 6, gap: 0, padding: 0, groupLayout: .init(preference: .sideBySide)))
        #expect(GroupTiling.gridPlan(for: windows(6), display: sideBySide) == nil)

        let short = Self.display(CGRect(x: 0, y: 0, width: 3840, height: 700),
                                 profile: .init(columns: 6, gap: 0, padding: 0))
        #expect(GroupTiling.gridPlan(for: windows(6), display: short) == nil)
    }

    @Test func layoutCountsSubtractPaddingAndGapsBeforeApplyingMinimums() throws {
        let frame = CGRect(x: 0, y: 0, width: 1304, height: 824)
        let exact = Self.display(frame)
        let short = Self.display(CGRect(x: 0, y: 0, width: 1304, height: 823))
        let narrow = Self.display(CGRect(x: 0, y: 0, width: 1303, height: 824))
        let strict = Self.display(narrow.visibleFrame,
                                  profile: .init(columns: 2, groupLayout: .init(preference: .sideBySide)))
        let four = try #require(GroupTiling.plan(for: windows(4), display: exact))
        #expect(four.frames.allSatisfy { $0.width == 640 && $0.height == 400 })
        #expect(GroupTiling.capacity(on: short) == 2)
        #expect(GroupTiling.plan(for: windows(3), display: short) == nil)
        let vertical = [action(.bottomHalf, on: narrow), action(.topHalf, on: narrow)]
        let alternate = try #require(GroupTiling.plan(for: vertical, display: narrow))
        #expect(alternate.frames == vertical)
        #expect(dimensions(alternate) == [1, 2] && !alternate.isGrid)
        #expect(GroupTiling.capacity(on: narrow) == 2)
        #expect(GroupTiling.capacity(on: strict) == 1)
        #expect(GroupTiling.plan(for: windows(2), display: strict) == nil)
    }

    @Test func portraitUsesItsVerticalOrderBeforeTryingTwoDimensions() throws {
        let display = Self.display(CGRect(x: 0, y: 0, width: 1400, height: 2000), ringLimit: 1)
        let margins = [action(.bottomHalf, on: display), action(.topHalf, on: display)]
        let two = try #require(GroupTiling.plan(for: margins, display: display))
        #expect(two.frames == margins && dimensions(two) == [1, 2])
        let three = try #require(GroupTiling.plan(for: windows(3), display: display))
        let four = try #require(GroupTiling.plan(for: windows(4), display: display))
        #expect(dimensions(three) == [1, 3])
        #expect(dimensions(four) == [2, 2])
        let preferred = Self.display(display.visibleFrame,
                                     profile: .init(columns: 2, groupLayout: .init(preference: .preferGrid)))
        let grid = try #require(GroupTiling.plan(for: windows(3), display: preferred))
        #expect(grid.isGrid && !grid.usesFullHeightSide)
        #expect(grid.frames.allSatisfy { $0.size == grid.frames[0].size })
    }

    @Test func perDisplayCapsSupportLargerGroupsAndLimitOtherwiseFittingTracks() throws {
        let frame = CGRect(x: 0, y: 0, width: 6000, height: 2000)
        let display = Self.display(frame, profile: .init(columns: 2,
            groupLayout: .init(maximumColumns: 6, maximumRows: 4)))
        #expect(GroupTiling.capacity(on: display) == 24)
        let advanced = try #require(GroupTiling.plan(for: windows(20), display: display))
        #expect(dimensions(advanced) == [5, 4])
        #expect(GroupTiling.plan(for: windows(25), display: display) == nil)
        let constrained = Self.display(frame, profile: .init(columns: 7,
            groupLayout: .init(maximumColumns: 2, maximumRows: 2)))
        #expect(GroupTiling.capacity(on: constrained) == 4)
        #expect(GroupTiling.plan(for: windows(5), display: constrained) == nil)
    }

    @Test func aPositiveSingleWindowFitsOnAnOtherwiseTooSmallDisplay() throws {
        let small = Self.display(CGRect(x: 0, y: 0, width: 200, height: 100))
        let empty = Self.display(CGRect(x: 0, y: 0, width: 200, height: 100),
                                 profile: .init(columns: 2, padding: 50))
        #expect(GroupTiling.capacity(on: small) == 1)
        #expect(GroupTiling.plan(for: windows(2), display: small) == nil)
        let one = try #require(GroupTiling.plan(for: windows(1), display: small))
        #expect(one.frames == [CGRect(x: 8, y: 8, width: 184, height: 84)])
        #expect(GroupTiling.capacity(on: empty) == 0)
        #expect(GroupTiling.plan(for: windows(1), display: empty) == nil)
        #expect(GroupTiling.plan(for: [], display: small) == nil)
    }

    @Test func landedGroupSizesAllowRoundingButRejectSqueezedWindows() {
        let legal = CGRect(x: 0, y: 0, width: 638, height: 398)
        let squeezed = CGRect(x: 0, y: 0, width: 636, height: 398)
        #expect(GroupTiling.preservesMinimumTileSize([legal, legal], on: Self.notebook))
        #expect(!GroupTiling.preservesMinimumTileSize([legal, legal], on: Self.notebook, tolerance: 0))
        #expect(!GroupTiling.preservesMinimumTileSize([legal, squeezed], on: Self.notebook))
        #expect(GroupTiling.preservesMinimumTileSize([squeezed], on: Self.notebook))
        #expect(!GroupTiling.preservesMinimumTileSize([.zero], on: Self.notebook))
    }

    @Test func displayTilingLimitsScaleAcrossLaptopsUltrawidesAndTVs() {
        let macbook14 = Self.display(CGRect(x: 0, y: 0, width: 1512, height: 945),
                                     profile: .init(columns: 2, gap: 0, padding: 0))
        let macbook16MoreSpace = Self.display(CGRect(x: 0, y: 0, width: 2056, height: 1280),
                                              profile: .init(columns: 3, gap: 0, padding: 0,
                                                             groupLayout: .init(minimumTileWidth: 500)))
        let ultrawide49 = Self.display(CGRect(x: 0, y: 0, width: 3840, height: 1047),
                                       profile: .init(columns: 6, gap: 0, padding: 0))
        let tv55 = Self.display(CGRect(x: 0, y: 0, width: 3840, height: 2125),
                                profile: .init(columns: 6, gap: 0, padding: 0))

        let lim14 = GroupTiling.limits(on: macbook14)
        #expect(lim14.maxColumns == 2 && lim14.maxRows == 2 && lim14.sideBySideCapacity == 2 && lim14.gridCapacity == 4)

        let lim16 = GroupTiling.limits(on: macbook16MoreSpace)
        #expect(lim16.maxColumns == 4 && lim16.maxRows == 3 && lim16.sideBySideCapacity == 4)

        let lim49 = GroupTiling.limits(on: ultrawide49)
        #expect(lim49.maxColumns == 6 && lim49.maxRows == 2 && lim49.sideBySideCapacity == 6 && lim49.gridCapacity == 12)
        #expect(lim49.summary(preference: .automatic).contains("6 side by side"))
        #expect(lim49.summary(preference: .automatic).contains("12"))

        let limTV = GroupTiling.limits(on: tv55)
        #expect(limTV.maxColumns == 6 && limTV.maxRows == 4)
        // Clamped user preference never exceeds physical display capacity.
        let clamped = GroupTiling.limits(on: macbook14, layout: .init(maximumColumns: 16, maximumRows: 4))
        #expect(clamped.effectiveColumns == 2 && clamped.effectiveRows == 2)

        // When either dimension cannot fit even one minimum tile, limits align with Space.capacity == 1.
        let wideShort = Self.display(CGRect(x: 0, y: 0, width: 2000, height: 300),
                                     profile: .init(columns: 4, gap: 0, padding: 0))
        let limWideShort = GroupTiling.limits(on: wideShort)
        #expect(GroupTiling.capacity(on: wideShort) == 1)
        #expect(limWideShort.maxColumns == 1 && limWideShort.maxRows == 1)
        #expect(limWideShort.sideBySideCapacity == 1 && limWideShort.gridCapacity == 1)

        let tallNarrow = Self.display(CGRect(x: 0, y: 0, width: 500, height: 1600),
                                      profile: .init(columns: 4, gap: 0, padding: 0))
        let limTallNarrow = GroupTiling.limits(on: tallNarrow)
        #expect(GroupTiling.capacity(on: tallNarrow) == 1)
        #expect(limTallNarrow.maxColumns == 1 && limTallNarrow.maxRows == 1)
        #expect(limTallNarrow.sideBySideCapacity == 1 && limTallNarrow.gridCapacity == 1 && limTallNarrow.isPortrait)
    }

    @Test func partiallyFilledTwoRowGridsEliminateEmptyCornersOnUltrawides() throws {
        let ultrawide = Self.display(CGRect(x: 0, y: 0, width: 3840, height: 1047),
                                     profile: .init(columns: 6, gap: 0, padding: 0,
                                                    groupLayout: .init(preference: .preferGrid, fullHeightSide: .right)))
        let five = try #require(GroupTiling.plan(for: windows(5), display: ultrawide))
        #expect(dimensions(five) == [3, 2] && five.usesFullHeightSide)
        #expect(LearnedSplit.coverage(of: five.frames, in: ultrawide.visibleFrame, gap: 0) >= 0.999)
        #expect(five.frames.contains { abs($0.maxX - 3840) <= 1 && abs($0.height - 1047) <= 1 })

        let seven = try #require(GroupTiling.plan(for: windows(7), display: ultrawide))
        #expect(dimensions(seven) == [4, 2] && seven.usesFullHeightSide)
        #expect(LearnedSplit.coverage(of: seven.frames, in: ultrawide.visibleFrame, gap: 0) >= 0.999)
    }

    @Test func fiveAndSixWindowGridsMinimiseTotalTravelDistance() throws {
        let six = Self.display(CGRect(x: 0, y: 0, width: 2400, height: 1000),
                               profile: .init(columns: 3, gap: 0, padding: 0), ringLimit: 2)
        // Greedy matching would lock w0 (midX 410) into col 0 top, forcing w1 (midX 100) to cross into col 1;
        // Hungarian assigns w1 → col 0 top and w0 → col 1 top for strictly lower total travel.
        let w = [
            CGRect(x: 210, y: 550, width: 400, height: 400),
            CGRect(x: 0, y: 550, width: 200, height: 400),
            CGRect(x: 100, y: 50, width: 400, height: 400),
            CGRect(x: 900, y: 50, width: 400, height: 400),
            CGRect(x: 1700, y: 550, width: 400, height: 400),
            CGRect(x: 1700, y: 50, width: 400, height: 400),
        ]
        let plan = try #require(GroupTiling.plan(for: w, display: six))
        #expect(plan.frames[1].minX == 0 && plan.frames[1].minY == 500)
        #expect(plan.frames[0].minX == 800 && plan.frames[0].minY == 500)
    }

    private static func display(_ frame: CGRect, profile: DisplayProfile = .init(columns: 2),
                                ringLimit: Int = 2) -> DisplayContext {
        DisplayContext(
            id: DisplayID(vendor: 1, model: 1, serial: 1, uuid: nil), visibleFrame: frame,
            range: ColumnRange(minCols: 1, maxCols: ringLimit, defaultCols: 1, maxRows: 1,
                               isPortrait: frame.height > frame.width),
            profile: profile)
    }

    private func dimensions(_ plan: GroupTilingPlan) -> [Int] { [plan.columns, plan.rows] }

    private func windows(_ count: Int) -> [CGRect] { Array(repeating: .zero, count: count) }

    private func action(_ action: WindowAction, on display: DisplayContext) -> CGRect {
        GridGeometry.frame(for: action, display: display, current: .zero)
    }

    private func rounded(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX.rounded(), y: frame.minY.rounded(),
               width: frame.width.rounded(), height: frame.height.rounded())
    }
}
