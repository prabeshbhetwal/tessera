import CoreGraphics
import Testing
@testable import TesseraCore

@Suite struct CompactTilingTests {
    private static let visible = CGRect(x: -1513, y: 90, width: 1513, height: 851)
    private static let profile = DisplayProfile(columns: 2, gap: 10, padding: 12)
    private static let compact = DisplayContext(
        id: GridGeometryTests.id, visibleFrame: visible,
        range: SizingRule.range(for: visible.insetBy(dx: 12, dy: 12).size, constants: .default),
        profile: profile
    )

    @Test func compactCapacityDoesNotDependOnPortraitRowHeight() {
        #expect(Self.compact.range.maxCols == 2)
        #expect(Self.compact.range.maxRows == 1)
        #expect(CompactTiling.capacity(on: Self.compact) == 4)
    }

    @Test func fourWindowsKeepTheirQuadrantsAndRespectGapAndPadding() {
        let topLeft = CGRect(x: -1501, y: 520.5, width: 739.5, height: 408.5)
        let bottomLeft = CGRect(x: -1501, y: 102, width: 739.5, height: 408.5)
        let topRight = CGRect(x: -751.5, y: 520.5, width: 739.5, height: 408.5)
        let bottomRight = CGRect(x: -751.5, y: 102, width: 739.5, height: 408.5)
        let expected = [bottomRight, topLeft, topRight, bottomLeft]
        #expect(CompactTiling.frames(for: expected.map(rounding), display: Self.compact) == expected)
    }

    @Test func threeWindowsKeepTheirFullHeightOnEitherSide() {
        let mirrored = [slot(.bottomLeftQuarter), slot(.rightHalf), slot(.topLeftQuarter)]
        let standard = [slot(.topRightQuarter), slot(.bottomRightQuarter), slot(.leftHalf)]
        for expected in [mirrored, standard] {
            #expect(CompactTiling.frames(for: expected.map(rounding), display: Self.compact) == expected)
        }
    }

    @Test func threeEvenTilesKeepTheirPositionsAndUseEqualQuarters() {
        let expected = [slot(.bottomRightQuarter), slot(.topLeftQuarter), slot(.topRightQuarter)]
        #expect(CompactTiling.frames(for: expected.map(rounding), display: Self.compact, evenly: true) == expected)
        #expect(expected.allSatisfy { $0.size == expected[0].size })
    }

    @Test func closingAQuarterCanGrowItsNeighbourIntoTheFullHalf() {
        let before = [slot(.topLeftQuarter), slot(.bottomLeftQuarter), slot(.topRightQuarter), slot(.bottomRightQuarter)]
        let remaining = Array(before.dropFirst())
        let filled = SplitFill.frames(filling: before[0], frames: remaining, gap: Self.profile.gap)
        #expect(filled == [slot(.leftHalf), before[2], before[3]])
    }

    @Test func anOverlapTiePlacesWindowsInColumnOrder() {
        let centre = GridGeometry.usableFrame(Self.visible, profile: Self.profile)
        let window = CGRect(x: centre.midX - 100, y: centre.midY - 100, width: 200, height: 200)
        let existing = Array(repeating: window, count: 4)
        #expect(CompactTiling.frames(for: existing, display: Self.compact)
                == [slot(.topLeftQuarter), slot(.bottomLeftQuarter), slot(.topRightQuarter), slot(.bottomRightQuarter)])
        #expect(CompactTiling.frames(for: Array(existing.prefix(3)), display: Self.compact)
                == [slot(.leftHalf), slot(.topRightQuarter), slot(.bottomRightQuarter)])
    }

    @Test func onlyThreeOrFourOverflowingWindowsUseCompactTiling() {
        let threeColumns = display(columns: 3)
        for count in [0, 1, 2, 5] {
            #expect(CompactTiling.frames(for: Array(repeating: .zero, count: count), display: Self.compact) == nil)
        }
        #expect(CompactTiling.frames(for: [.zero, .zero, .zero], display: threeColumns) == nil)
        #expect(CompactTiling.frames(for: [.zero, .zero, .zero, .zero], display: threeColumns)?.count == 4)
        #expect(CompactTiling.capacity(on: threeColumns) == 4)
    }

    @Test func widePortraitAndSingleColumnLayoutsKeepTheirUsualCapacity() {
        for (display, expected) in [(GridGeometryTests.chg90, GridGeometryTests.chg90.range.maxCols),
                                   (display(columns: 2, portrait: true), 2), (display(columns: 1), 1)] {
            #expect(CompactTiling.capacity(on: display) == expected)
            #expect(CompactTiling.frames(for: [.zero, .zero, .zero, .zero], display: display) == nil)
        }
    }

    @Test func quartersNeedPositiveWidthAndHeight() {
        let tooLargeGap = display(columns: 2, gap: Self.visible.height)
        let noAreaAfterPadding = display(columns: 2, padding: Self.visible.height)
        for display in [tooLargeGap, noAreaAfterPadding] {
            #expect(CompactTiling.capacity(on: display) == 2)
            #expect(CompactTiling.frames(for: [.zero, .zero, .zero, .zero], display: display) == nil)
        }
    }

    private func display(columns: Int, portrait: Bool = false, gap: CGFloat = 10, padding: CGFloat = 12) -> DisplayContext {
        let visible = portrait
            ? CGRect(x: 10, y: 20, width: Self.visible.height, height: Self.visible.width)
            : Self.visible
        return DisplayContext(
            id: GridGeometryTests.id, visibleFrame: visible,
            range: ColumnRange(minCols: 1, maxCols: columns, defaultCols: columns, maxRows: 1, isPortrait: portrait),
            profile: DisplayProfile(columns: columns, gap: gap, padding: padding)
        )
    }

    private func slot(_ action: WindowAction) -> CGRect {
        GridGeometry.frame(for: action, display: Self.compact, current: .zero)
    }

    private func rounding(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX.rounded(), y: frame.minY.rounded(),
               width: frame.width.rounded(), height: frame.height.rounded())
    }
}
