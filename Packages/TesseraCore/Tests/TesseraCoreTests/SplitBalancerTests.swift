import CoreGraphics
import Foundation
import Testing
@testable import TesseraCore

@Suite struct SplitBalancerTests {
    private static let ultrawide = CGRect(x: 0, y: 0, width: 3840, height: 1047)
    private static let macbook14 = CGRect(x: 0, y: 0, width: 1512, height: 945)
    private static let portrait = CGRect(x: 0, y: 0, width: 1080, height: 1920)
    private static let minTile = CGSize(width: 640, height: 400)

    @Test func fourWindowUltrawideCornerSnapAutoPairsAndClosesGaps() throws {
        let row = [
            CGRect(x: 0, y: 0, width: 960, height: 1047),
            CGRect(x: 960, y: 0, width: 960, height: 1047),
            CGRect(x: 1920, y: 0, width: 960, height: 1047),
            CGRect(x: 2880, y: 0, width: 960, height: 1047),
        ]
        // Snap Chery (index 2) to Top-Right Quarter.
        let topRight = CGRect(x: 1920, y: 523.5, width: 1920, height: 523.5)
        let after = try #require(SplitBalancer.rebalanceAfterSnap(
            targetIndex: 2, goal: topRight, currentFrames: row, usable: Self.ultrawide,
            gap: 0, portrait: false, minimumTileSize: Self.minTile, maxColumns: 6, maxRows: 2,
            allowsOverflowStacking: true))

        #expect(after[2] == topRight)
        // Claude (index 3) drops directly under Chery with matched width.
        #expect(approx(after[3], CGRect(x: 1920, y: 0, width: 1920, height: 523.5)))
        // T3 and YouTube fill the left half with zero gaps.
        #expect(approx(after[0], CGRect(x: 0, y: 0, width: 960, height: 1047)))
        #expect(approx(after[1], CGRect(x: 960, y: 0, width: 960, height: 1047)))
        #expect(!SplitReflow.stacked(after))
        #expect(LearnedSplit.coverage(of: after, in: Self.ultrawide, gap: 0) >= 0.999)
    }

    @Test func interiorColumnCornerSnapKeepsFarRightSteadyAndClosesMiddleGap() throws {
        let row = [
            CGRect(x: 0, y: 0, width: 960, height: 1047),
            CGRect(x: 960, y: 0, width: 960, height: 1047),
            CGRect(x: 1920, y: 0, width: 960, height: 1047),
            CGRect(x: 2880, y: 0, width: 960, height: 1047),
        ]
        // Column 5 of 6, top half (matches the user's screenshot scenario).
        let col5Top = CGRect(x: 2560, y: 523.5, width: 640, height: 523.5)
        let after = try #require(SplitBalancer.rebalanceAfterSnap(
            targetIndex: 2, goal: col5Top, currentFrames: row, usable: Self.ultrawide,
            gap: 0, portrait: false, minimumTileSize: Self.minTile, maxColumns: 6, maxRows: 2,
            allowsOverflowStacking: true))

        #expect(after[2] == col5Top)
        // YouTube pairs under Chery so Claude stays on the far right without jumping across Chery.
        #expect(approx(after[1], CGRect(x: 2560, y: 0, width: 640, height: 523.5)))
        #expect(approx(after[0], CGRect(x: 0, y: 0, width: 2560, height: 1047)))
        #expect(approx(after[3], CGRect(x: 3200, y: 0, width: 640, height: 1047)))
        #expect(!SplitReflow.stacked(after))
        #expect(LearnedSplit.coverage(of: after, in: Self.ultrawide, gap: 0) >= 0.999)
    }

    @Test func chainedCornerSwapAndFullHeightSnapPreserveStackedPair() throws {
        // Start from [T3 | YouTube | Chery/Claude].
        let mixed = [
            CGRect(x: 0, y: 0, width: 960, height: 1047),
            CGRect(x: 960, y: 0, width: 960, height: 1047),
            CGRect(x: 1920, y: 523.5, width: 1920, height: 523.5),
            CGRect(x: 1920, y: 0, width: 1920, height: 523.5),
        ]
        // Snap YouTube (index 1) into Bottom-Right (Claude's spot).
        let bottomRight = CGRect(x: 1920, y: 0, width: 1920, height: 523.5)
        let swapped = try #require(SplitBalancer.rebalanceAfterSnap(
            targetIndex: 1, goal: bottomRight, currentFrames: mixed, usable: Self.ultrawide,
            gap: 0, portrait: false, minimumTileSize: Self.minTile, maxColumns: 6, maxRows: 2,
            allowsOverflowStacking: true))

        #expect(swapped[1] == bottomRight)
        #expect(approx(swapped[2], CGRect(x: 1920, y: 523.5, width: 1920, height: 523.5)))
        // Claude (index 3) popped out into a full-height column beside T3.
        #expect(abs(swapped[3].height - 1047) <= 1)
        #expect(abs(swapped[0].height - 1047) <= 1)
        #expect(LearnedSplit.coverage(of: swapped, in: Self.ultrawide, gap: 0) >= 0.999)

        // Next snap: T3 to Left 1/3 (0..1280) preserves the [Chery/YouTube] stacked column!
        let leftThird = CGRect(x: 0, y: 0, width: 1280, height: 1047)
        let chained = try #require(SplitBalancer.rebalanceAfterSnap(
            targetIndex: 0, goal: leftThird, currentFrames: swapped, usable: Self.ultrawide,
            gap: 0, portrait: false, minimumTileSize: Self.minTile, maxColumns: 6, maxRows: 2,
            allowsOverflowStacking: true))
        #expect(chained[0] == leftThird)
        #expect(abs(chained[2].minX - chained[1].minX) <= 1)
        #expect(abs(chained[2].width - chained[1].width) <= 1)
        #expect(abs(chained[2].minY - chained[1].maxY) <= 1)
        #expect(LearnedSplit.coverage(of: chained, in: Self.ultrawide, gap: 0) >= 0.999)
    }

    @Test func twoWindowCornerSnapLeavesOpenCornerForThirdWindow() throws {
        let pair = [
            CGRect(x: 0, y: 0, width: 752, height: 945),
            CGRect(x: 760, y: 0, width: 752, height: 945),
        ]
        let topRight = CGRect(x: 760, y: 476.5, width: 752, height: 468.5)
        let after = try #require(SplitBalancer.rebalanceAfterSnap(
            targetIndex: 1, goal: topRight, currentFrames: pair, usable: Self.macbook14,
            gap: 8, portrait: false, minimumTileSize: Self.minTile, maxColumns: 2, maxRows: 2,
            allowsOverflowStacking: true))

        #expect(after[1] == topRight)
        #expect(approx(after[0], CGRect(x: 0, y: 0, width: 752, height: 945)))
        let slot = try #require(SplitBalancer.openCornerSlot(in: after, usable: Self.macbook14, gap: 8, portrait: false))
        #expect(approx(slot, CGRect(x: 760, y: 0, width: 752, height: 468.5)))
    }

    @Test func focusMovesDoNotRebalance() {
        let pair = [
            CGRect(x: 0, y: 0, width: 752, height: 945),
            CGRect(x: 760, y: 0, width: 752, height: 945),
        ]
        let centred = CGRect(x: 356, y: 172, width: 800, height: 600)
        #expect(SplitBalancer.isFocusMove(Self.macbook14, usable: Self.macbook14, gap: 8))
        #expect(SplitBalancer.isFocusMove(centred, usable: Self.macbook14, gap: 8))
        #expect(SplitBalancer.rebalanceAfterSnap(
            targetIndex: 0, goal: Self.macbook14, currentFrames: pair, usable: Self.macbook14,
            gap: 8, portrait: false, minimumTileSize: Self.minTile, maxColumns: 2, maxRows: 2,
            allowsOverflowStacking: true) == nil)
        #expect(SplitBalancer.rebalanceAfterSnap(
            targetIndex: 0, goal: centred, currentFrames: pair, usable: Self.macbook14,
            gap: 8, portrait: false, minimumTileSize: Self.minTile, maxColumns: 2, maxRows: 2,
            allowsOverflowStacking: true) == nil)
    }

    @Test func fullWidthTopHalfRebalancesOppositeHalfAndChainsOnClose() throws {
        let three = [
            CGRect(x: 0, y: 0, width: 496, height: 945),
            CGRect(x: 504, y: 0, width: 500, height: 945),
            CGRect(x: 1012, y: 0, width: 500, height: 945),
        ]
        let topHalf = CGRect(x: 0, y: 476.5, width: 1512, height: 468.5)
        let after = try #require(SplitBalancer.rebalanceAfterSnap(
            targetIndex: 0, goal: topHalf, currentFrames: three, usable: Self.macbook14,
            gap: 8, portrait: false, minimumTileSize: Self.minTile, maxColumns: 2, maxRows: 2,
            allowsOverflowStacking: true))

        #expect(after[0] == topHalf)
        #expect(approx(after[1], CGRect(x: 0, y: 0, width: 752, height: 468.5)))
        #expect(approx(after[2], CGRect(x: 760, y: 0, width: 752, height: 468.5)))

        // Closing one bottom window expands the other across the full bottom half.
        let closedBottom = try #require(SplitBalancer.rebalanceAfterClose(
            survivors: [after[0], after[1]], closed: [after[2]], usable: Self.macbook14, gap: 8, portrait: false))
        #expect(closedBottom.inTrackCornerClose)
        #expect(approx(closedBottom.frames[0], topHalf))
        #expect(approx(closedBottom.frames[1], CGRect(x: 0, y: 0, width: 1512, height: 468.5)))

        // Closing the top full-width window expands the two bottom windows to full height!
        let closedTop = try #require(SplitBalancer.rebalanceAfterClose(
            survivors: [after[1], after[2]], closed: [after[0]], usable: Self.macbook14, gap: 8, portrait: false))
        #expect(!closedTop.inTrackCornerClose)
        #expect(approx(closedTop.frames[0], CGRect(x: 0, y: 0, width: 752, height: 945)))
        #expect(approx(closedTop.frames[1], CGRect(x: 760, y: 0, width: 752, height: 945)))
    }

    @Test func sideBySidePreferenceBlocksOverflowStackingWhileAutomaticStacks() throws {
        let three = [
            CGRect(x: 0, y: 0, width: 752, height: 945),
            CGRect(x: 760, y: 476.5, width: 752, height: 468.5),
            CGRect(x: 760, y: 0, width: 752, height: 468.5),
        ]
        // Snap window 1 to Left Half on 14" MacBook: right half can only hold 1 column (752 < 2*640).
        let leftHalf = CGRect(x: 0, y: 0, width: 752, height: 945)
        let stacked = try #require(SplitBalancer.rebalanceAfterSnap(
            targetIndex: 1, goal: leftHalf, currentFrames: three, usable: Self.macbook14,
            gap: 8, portrait: false, minimumTileSize: Self.minTile, maxColumns: 2, maxRows: 2,
            allowsOverflowStacking: true))
        #expect(stacked[1] == leftHalf)
        #expect(abs(stacked[0].minX - 760) <= 1 && abs(stacked[2].minX - 760) <= 1)
        #expect(LearnedSplit.coverage(of: stacked, in: Self.macbook14, gap: 8) >= 0.999)

        let blocked = SplitBalancer.rebalanceAfterSnap(
            targetIndex: 1, goal: leftHalf, currentFrames: three, usable: Self.macbook14,
            gap: 8, portrait: false, minimumTileSize: Self.minTile, maxColumns: 2, maxRows: 2,
            allowsOverflowStacking: false)
        #expect(blocked == nil)
    }

    @Test func closeCasesEliminateStrandedCornersAndPreserveUnrelatedStacks() throws {
        // 1. In-track corner close: closing Chery expands Claude to full height, leaving T3 & YouTube untouched.
        let t3 = CGRect(x: 0, y: 0, width: 1000, height: 1047)
        let yt = CGRect(x: 1000, y: 0, width: 1200, height: 1047)
        let chery = CGRect(x: 2200, y: 523.5, width: 1640, height: 523.5)
        let claude = CGRect(x: 2200, y: 0, width: 1640, height: 523.5)
        let cornerClose = try #require(SplitBalancer.rebalanceAfterClose(
            survivors: [t3, yt, claude], closed: [chery], usable: Self.ultrawide, gap: 0, portrait: false))
        #expect(cornerClose.inTrackCornerClose)
        #expect(approx(cornerClose.frames[0], t3))
        #expect(approx(cornerClose.frames[1], yt))
        #expect(approx(cornerClose.frames[2], CGRect(x: 2200, y: 0, width: 1640, height: 1047)))

        // 2. Full-column close beside stacked pair: closing YouTube widens T3 and [Chery/Claude] proportionally.
        let colClose = try #require(SplitBalancer.rebalanceAfterClose(
            survivors: [t3, chery, claude], closed: [yt], usable: Self.ultrawide, gap: 0, portrait: false))
        #expect(!colClose.inTrackCornerClose)
        #expect(abs(colClose.frames[1].minX - colClose.frames[2].minX) <= 1)
        #expect(abs(colClose.frames[1].width - colClose.frames[2].width) <= 1)
        #expect(LearnedSplit.coverage(of: colClose.frames, in: Self.ultrawide, gap: 0) >= 0.999)

        // 3. Screenshot scenario (gapped + stranded half-height Chery): closing Claude heals BOTH gap and corner!
        let strandedChery = CGRect(x: 2560, y: 523.5, width: 640, height: 523.5)
        let farClaude = CGRect(x: 3200, y: 0, width: 640, height: 1047)
        let healed = try #require(SplitBalancer.rebalanceAfterClose(
            survivors: [CGRect(x: 0, y: 0, width: 960, height: 1047),
                        CGRect(x: 960, y: 0, width: 960, height: 1047),
                        strandedChery],
            closed: [farClaude], usable: Self.ultrawide, gap: 0, portrait: false))
        #expect(!healed.inTrackCornerClose)
        #expect(healed.frames.allSatisfy { abs($0.height - 1047) <= 1 })
        #expect(LearnedSplit.coverage(of: healed.frames, in: Self.ultrawide, gap: 0) >= 0.999)
    }

    @Test func portraitDisplaySymmetryAndCoverageGuard() throws {
        let rows = [
            CGRect(x: 0, y: 1280, width: 1080, height: 640),
            CGRect(x: 0, y: 640, width: 1080, height: 640),
            CGRect(x: 0, y: 0, width: 1080, height: 640),
        ]
        // Top-left corner on portrait pairs a neighbour in top-right and expands the 3rd across the bottom.
        let topLeft = CGRect(x: 0, y: 960, width: 540, height: 960)
        let after = try #require(SplitBalancer.rebalanceAfterSnap(
            targetIndex: 0, goal: topLeft, currentFrames: rows, usable: Self.portrait,
            gap: 0, portrait: true, minimumTileSize: CGSize(width: 400, height: 500),
            maxColumns: 2, maxRows: 3, allowsOverflowStacking: true))
        #expect(after[0] == topLeft)
        #expect(LearnedSplit.coverage(of: after, in: Self.portrait, gap: 0) >= 0.999)

        let key = SplitKey(display: "C49", bundleIDs: ["a", "b"])
        let gapped = LearnedSplit(key: key, slots: [
            Slot(bundleID: "a", rect: UnitRect(x: 0, y: 0, width: 0.4, height: 1)),
            Slot(bundleID: "b", rect: UnitRect(x: 0.6, y: 0, width: 0.4, height: 1)),
        ], updated: Date())
        let fullWithLargeGap = LearnedSplit(key: key, slots: [
            Slot(bundleID: "a", rect: UnitRect(x: 0, y: 0, width: 0.48, height: 1)),
            Slot(bundleID: "b", rect: UnitRect(x: 0.52, y: 0, width: 0.48, height: 1)),
        ], updated: Date())
        #expect(!SplitBalancer.hasFullCoverage(gapped, usable: Self.ultrawide, gap: 0))
        #expect(SplitBalancer.hasFullCoverage(fullWithLargeGap, usable: CGRect(x: 0, y: 0, width: 1000, height: 1000), gap: 40))
    }

    @Test func interiorSnapNeverExceedsMaxColumnsAcrossBothStrips() {
        // 5 windows across 3840px with maxColumns = 4, snapping window 2 to an interior strip (1280..1920)
        // leaves 2 windows on the left and 2 on the right; without overflow stacking, 2+1+2 = 5 > maxColumns (4).
        let row = [
            CGRect(x: 0, y: 0, width: 640, height: 1047),
            CGRect(x: 640, y: 0, width: 640, height: 1047),
            CGRect(x: 1280, y: 0, width: 640, height: 1047),
            CGRect(x: 1920, y: 0, width: 960, height: 1047),
            CGRect(x: 2880, y: 0, width: 960, height: 1047),
        ]
        let interior = CGRect(x: 1280, y: 0, width: 640, height: 1047)
        let disallowed = SplitBalancer.rebalanceAfterSnap(
            targetIndex: 2, goal: interior, currentFrames: row, usable: Self.ultrawide,
            gap: 0, portrait: false, minimumTileSize: Self.minTile, maxColumns: 4, maxRows: 2,
            allowsOverflowStacking: false)
        #expect(disallowed == nil)
    }

    private func approx(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 1.5) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}
