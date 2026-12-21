import CoreGraphics
import Testing
@testable import TesseraCore

@Suite struct SplitBalancerGeometryTests {
    @Test func allocateProportionallyIsDeterministicAndPreservesFullBudget() {
        let weights = [630.0, 640.0, 1290.0]
        for _ in 0..<20 {
            let sizes = SplitBalancer.allocateProportionally(weights: weights, budget: 2544, minimum: 640)
            #expect(sizes.count == 3)
            #expect(abs(sizes[0] - 640) < 0.001)
            #expect(abs(sizes[1] - 640) < 0.001)
            #expect(abs(sizes[2] - 1264) < 0.001)
            #expect(abs(sizes.reduce(0, +) - 2544) < 0.001)
        }

        let reversed = SplitBalancer.allocateProportionally(weights: [1290, 640, 630], budget: 2544, minimum: 640)
        #expect(abs(reversed[0] - 1264) < 0.001 && abs(reversed[1] - 640) < 0.001 && abs(reversed[2] - 640) < 0.001)
        #expect(abs(reversed.reduce(0, +) - 2544) < 0.001)

        let middle = SplitBalancer.allocateProportionally(weights: [640, 1290, 630], budget: 2544, minimum: 640)
        #expect(abs(middle[0] - 640) < 0.001 && abs(middle[1] - 1264) < 0.001 && abs(middle[2] - 640) < 0.001)
        #expect(abs(middle.reduce(0, +) - 2544) < 0.001)
    }

    @Test func allocateProportionallyHandlesMultiPassClampingAndTightBudgets() {
        // Pass 1 clamps item 0 (100 < 600); pass 2 sees item 1 drop to 515.8 < 600 and clamps it too.
        let cascaded = SplitBalancer.allocateProportionally(weights: [100, 700, 1200], budget: 2000, minimum: 600)
        #expect(abs(cascaded[0] - 600) < 0.001)
        #expect(abs(cascaded[1] - 600) < 0.001)
        #expect(abs(cascaded[2] - 800) < 0.001)
        #expect(abs(cascaded.reduce(0, +) - 2000) < 0.001)

        // Exact minimum budget splits evenly at floor.
        let exactFloor = SplitBalancer.allocateProportionally(weights: [100, 200, 1620], budget: 1920, minimum: 640)
        #expect(exactFloor.allSatisfy { abs($0 - 640) < 0.001 })
        #expect(abs(exactFloor.reduce(0, +) - 1920) < 0.001)

        // Budget below count * minimum degrades floor to budget / count without losing width.
        let tight = SplitBalancer.allocateProportionally(weights: [100, 500, 600], budget: 1200, minimum: 640)
        #expect(tight.allSatisfy { abs($0 - 400) < 0.001 })
        #expect(abs(tight.reduce(0, +) - 1200) < 0.001)

        #expect(SplitBalancer.allocateProportionally(weights: [], budget: 1000, minimum: 100).isEmpty)
    }

    @Test func cornerSnapReturnsNilWhenExistingPartnersExceedCrossCellOrMinimumBounds() {
        // 1. Cross-cell count exceeds maxRows even when vertical space is abundant.
        let tallDisplay = CGRect(x: 0, y: 0, width: 3840, height: 2000)
        let goal = CGRect(x: 1920, y: 1000, width: 1920, height: 1000)
        let manyPartnersFrames = [
            CGRect(x: 0, y: 0, width: 960, height: 2000),
            CGRect(x: 960, y: 0, width: 960, height: 2000),
            CGRect(x: 1920, y: 660, width: 1920, height: 340),
            CGRect(x: 1920, y: 330, width: 1920, height: 330),
            CGRect(x: 1920, y: 0, width: 1920, height: 330),
        ]
        let exceedsMaxRows = SplitBalancer.rebalanceAfterSnap(
            targetIndex: 1, goal: goal, currentFrames: manyPartnersFrames, usable: tallDisplay,
            gap: 0, portrait: false, minimumTileSize: CGSize(width: 640, height: 400),
            maxColumns: 6, maxRows: 2, allowsOverflowStacking: true)
        #expect(exceedsMaxRows == nil)

        // 2. Partner count fits maxRows, but partner crossBudget < SplitReflow.minimumSide * count.
        let shortDisplay = CGRect(x: 0, y: 0, width: 3840, height: 600)
        let shortGoal = CGRect(x: 1920, y: 308, width: 1920, height: 292)
        let squeezedPartnersFrames = [
            CGRect(x: 0, y: 0, width: 960, height: 600),
            CGRect(x: 960, y: 0, width: 960, height: 600),
            CGRect(x: 1920, y: 200, width: 1920, height: 100),
            CGRect(x: 1920, y: 100, width: 1920, height: 100),
            CGRect(x: 1920, y: 0, width: 1920, height: 100),
        ]
        let exceedsBudget = SplitBalancer.rebalanceAfterSnap(
            targetIndex: 1, goal: shortGoal, currentFrames: squeezedPartnersFrames, usable: shortDisplay,
            gap: 8, portrait: false, minimumTileSize: CGSize(width: 640, height: 200),
            maxColumns: 6, maxRows: 4, allowsOverflowStacking: true)
        #expect(exceedsBudget == nil)
    }

    @Test func cornerSnapCountsTargetTowardCrossCellCapacityInBothPaths() throws {
        // Path A (existing partners): 2 existing partners + 1 snapped target = 3 cross cells.
        let tallDisplay = CGRect(x: 0, y: 0, width: 3840, height: 1500)
        let topRightGoal = CGRect(x: 1920, y: 1000, width: 1920, height: 500)
        let twoExistingPartners = [
            CGRect(x: 0, y: 0, width: 960, height: 1500),
            CGRect(x: 960, y: 0, width: 960, height: 1500),
            CGRect(x: 1920, y: 500, width: 1920, height: 500),
            CGRect(x: 1920, y: 0, width: 1920, height: 500),
        ]
        // Over-capacity: 2 existing partners + target = 3 > maxRows (2).
        let overCapacityExisting = SplitBalancer.rebalanceAfterSnap(
            targetIndex: 1, goal: topRightGoal, currentFrames: twoExistingPartners, usable: tallDisplay,
            gap: 0, portrait: false, minimumTileSize: CGSize(width: 640, height: 300),
            maxColumns: 6, maxRows: 2, allowsOverflowStacking: true)
        #expect(overCapacityExisting == nil)

        // At-capacity: 2 existing partners + target = 3 <= maxRows (3).
        let atCapacityExisting = try #require(SplitBalancer.rebalanceAfterSnap(
            targetIndex: 1, goal: topRightGoal, currentFrames: twoExistingPartners, usable: tallDisplay,
            gap: 0, portrait: false, minimumTileSize: CGSize(width: 640, height: 300),
            maxColumns: 6, maxRows: 3, allowsOverflowStacking: true))
        #expect(atCapacityExisting[1] == topRightGoal)
        #expect(abs(atCapacityExisting[2].height - 500) < 1 && abs(atCapacityExisting[3].height - 500) < 1)
        #expect(LearnedSplit.coverage(of: atCapacityExisting, in: tallDisplay, gap: 0) >= 0.999)

        // Path B (newly selected partner): 1 selected partner + 1 snapped target = 2 cross cells.
        let wideDisplay = CGRect(x: 0, y: 0, width: 3840, height: 1000)
        let cornerGoal = CGRect(x: 1920, y: 500, width: 1920, height: 500)
        let threeColumns = [
            CGRect(x: 0, y: 0, width: 1280, height: 1000),
            CGRect(x: 1280, y: 0, width: 1280, height: 1000),
            CGRect(x: 2560, y: 0, width: 1280, height: 1000),
        ]
        // Over-capacity: 1 selected partner + target = 2 > maxRows (1).
        let overCapacitySelected = SplitBalancer.rebalanceAfterSnap(
            targetIndex: 1, goal: cornerGoal, currentFrames: threeColumns, usable: wideDisplay,
            gap: 0, portrait: false, minimumTileSize: CGSize(width: 640, height: 300),
            maxColumns: 6, maxRows: 1, allowsOverflowStacking: true)
        #expect(overCapacitySelected == nil)

        // At-capacity: 1 selected partner + target = 2 <= maxRows (2).
        let atCapacitySelected = try #require(SplitBalancer.rebalanceAfterSnap(
            targetIndex: 1, goal: cornerGoal, currentFrames: threeColumns, usable: wideDisplay,
            gap: 0, portrait: false, minimumTileSize: CGSize(width: 640, height: 300),
            maxColumns: 6, maxRows: 2, allowsOverflowStacking: true))
        #expect(atCapacitySelected[1] == cornerGoal)
        #expect(atCapacitySelected[2] == CGRect(x: 1920, y: 0, width: 1920, height: 500))
        #expect(atCapacitySelected[0] == CGRect(x: 0, y: 0, width: 1920, height: 1000))

        // Portrait symmetry on newly selected partner path (cross axis = columns).
        let portraitDisplay = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        let portraitRows = [
            CGRect(x: 0, y: 1280, width: 1080, height: 640),
            CGRect(x: 0, y: 640, width: 1080, height: 640),
            CGRect(x: 0, y: 0, width: 1080, height: 640),
        ]
        let portraitGoal = CGRect(x: 0, y: 960, width: 540, height: 960)
        let portraitOver = SplitBalancer.rebalanceAfterSnap(
            targetIndex: 0, goal: portraitGoal, currentFrames: portraitRows, usable: portraitDisplay,
            gap: 0, portrait: true, minimumTileSize: CGSize(width: 400, height: 500),
            maxColumns: 1, maxRows: 3, allowsOverflowStacking: true)
        #expect(portraitOver == nil)
        let portraitAtCap = SplitBalancer.rebalanceAfterSnap(
            targetIndex: 0, goal: portraitGoal, currentFrames: portraitRows, usable: portraitDisplay,
            gap: 0, portrait: true, minimumTileSize: CGSize(width: 400, height: 500),
            maxColumns: 2, maxRows: 3, allowsOverflowStacking: true)
        #expect(portraitAtCap != nil)
    }

    @Test func cornerSnapEnforcesConfiguredMinimumTileSizeForFeasibilityAndAllocation() throws {
        // 1. Existing-partner feasibility rejects when custom minCross exceeds partner cross budget
        //    (500 pt fits 2 * 120 pt SplitReflow.minimumSide, but NOT 2 * 300 pt custom minTile.height).
        let display = CGRect(x: 0, y: 0, width: 3840, height: 1000)
        let halfGoal = CGRect(x: 1920, y: 500, width: 1920, height: 500)
        let existingTwo = [
            CGRect(x: 0, y: 0, width: 960, height: 1000),
            CGRect(x: 960, y: 0, width: 960, height: 1000),
            CGRect(x: 1920, y: 250, width: 1920, height: 250),
            CGRect(x: 1920, y: 0, width: 1920, height: 250),
        ]
        let infeasibleExisting = SplitBalancer.rebalanceAfterSnap(
            targetIndex: 1, goal: halfGoal, currentFrames: existingTwo, usable: display,
            gap: 0, portrait: false, minimumTileSize: CGSize(width: 640, height: 300),
            maxColumns: 6, maxRows: 3, allowsOverflowStacking: true)
        #expect(infeasibleExisting == nil)

        // 2. Newly-selected partner feasibility rejects when partnerC < custom minCross (300 < 350).
        let tallGoal = CGRect(x: 1920, y: 300, width: 1920, height: 700)
        let threeCols = [
            CGRect(x: 0, y: 0, width: 1280, height: 1000),
            CGRect(x: 1280, y: 0, width: 1280, height: 1000),
            CGRect(x: 2560, y: 0, width: 1280, height: 1000),
        ]
        let infeasibleSelected = SplitBalancer.rebalanceAfterSnap(
            targetIndex: 1, goal: tallGoal, currentFrames: threeCols, usable: display,
            gap: 0, portrait: false, minimumTileSize: CGSize(width: 640, height: 350),
            maxColumns: 6, maxRows: 2, allowsOverflowStacking: true)
        #expect(infeasibleSelected == nil)
        let feasibleSelected = SplitBalancer.rebalanceAfterSnap(
            targetIndex: 1, goal: tallGoal, currentFrames: threeCols, usable: display,
            gap: 0, portrait: false, minimumTileSize: CGSize(width: 640, height: 300),
            maxColumns: 6, maxRows: 2, allowsOverflowStacking: true)
        #expect(feasibleSelected != nil)

        // 3. Proportional allocation clamps small existing partner to configured minCross (250 pt),
        //    NOT SplitReflow.minimumSide (120 pt).
        let tallDisplay = CGRect(x: 0, y: 0, width: 3840, height: 1200)
        let topGoal = CGRect(x: 1920, y: 700, width: 1920, height: 500) // partnerC = 0..700 (700 pt)
        let skewedPartners = [
            CGRect(x: 0, y: 0, width: 960, height: 1200),
            CGRect(x: 960, y: 0, width: 960, height: 1200),
            CGRect(x: 1920, y: 600, width: 1920, height: 100), // weight 100 -> must clamp to 250
            CGRect(x: 1920, y: 0, width: 1920, height: 600),   // weight 600 -> receives 450
        ]
        let allocated = try #require(SplitBalancer.rebalanceAfterSnap(
            targetIndex: 1, goal: topGoal, currentFrames: skewedPartners, usable: tallDisplay,
            gap: 0, portrait: false, minimumTileSize: CGSize(width: 640, height: 250),
            maxColumns: 6, maxRows: 3, allowsOverflowStacking: true))
        #expect(abs(allocated[2].height - 250) < 0.5)
        #expect(abs(allocated[3].height - 450) < 0.5)
        #expect(LearnedSplit.coverage(of: allocated, in: tallDisplay, gap: 0) >= 0.999)
    }

    @Test func balancedSnapCountsTheTargetTrackAndFullWidthBand() {
        let usable = CGRect(x: 0, y: 0, width: 2000, height: 1000)
        let left = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let right = CGRect(x: 1000, y: 0, width: 1000, height: 1000)
        let corner = CGRect(x: 0, y: 500, width: 1000, height: 500)
        let top = CGRect(x: 0, y: 500, width: 2000, height: 500)
        for (goal, columns, rows) in [(left, 1, 2), (corner, 1, 2), (top, 2, 1)] {
            #expect(SplitBalancer.rebalanceAfterSnap(
                targetIndex: 0, goal: goal, currentFrames: [left, right], usable: usable,
                gap: 0, portrait: false, minimumTileSize: CGSize(width: 640, height: 400),
                maxColumns: columns, maxRows: rows, allowsOverflowStacking: true) == nil)
        }
    }

}
