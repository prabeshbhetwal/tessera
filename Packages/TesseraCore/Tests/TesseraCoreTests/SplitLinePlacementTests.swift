import CoreGraphics
import Testing
@testable import TesseraCore

@Suite struct SplitLinePlacementTests {
    private func rect(_ start: CGFloat, _ width: CGFloat) -> CGRect {
        CGRect(x: start, y: 60, width: width, height: 800)
    }

    @Test func adjacentMinimumWidthsAndAConstrainedFollower() throws {
        let goals = [rect(0, 250), rect(250, 250), rect(500, 250), rect(750, 250)]
        var line = try #require(SplitLinePlacement(goals: goals))
        let actual = [goals[0], rect(250, 300), rect(450, 300), goals[3]]
        let plan = line.fit(requested: goals, landed: actual)
        let first = try #require(plan)
        #expect(first == [rect(0, 250), rect(250, 300), rect(550, 300), rect(850, 150)])

        var next = first
        next[3] = rect(800, 200)
        #expect(line.fit(requested: first, landed: next)
            == [rect(0, 200), rect(200, 300), rect(500, 300), rect(800, 200)])
    }

    @Test func columnMaintainsOffsetsAndUnequalSavedGapsInInputOrder() throws {
        func slot(_ start: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: -800, y: start, width: 800, height: height)
        }
        let goals = [slot(-200, 400), slot(-650, 350), slot(216, 184)]
        var line = try #require(SplitLinePlacement(goals: goals))
        let landed = [slot(-200, 490), slot(-650, 320), goals[2]]
        #expect(line.fit(requested: goals, landed: landed)
            == [slot(-230, 490), slot(-650, 320), slot(276, 124)])
    }

    @Test func aNarrowFixedSizeUtilityKeepsItsWidthAndTheNeighbourCoversTheRest() throws {
        let goals = [rect(40, 300), rect(350, 300)]
        var line = try #require(SplitLinePlacement(goals: goals))
        #expect(line.fit(requested: goals, landed: [rect(40, 80), goals[1]])
            == [rect(40, 80), rect(130, 520)])
    }

    @Test func aGrowingWindowRedistributesSpaceAcrossAllNeighboursAtTheConfiguredFloor() throws {
        let goals = [rect(0, 650), rect(660, 650), rect(1320, 650)]
        let landed = [rect(0, 670), goals[1], goals[2]]
        var line = try #require(SplitLinePlacement(goals: goals, minimumSize: CGSize(width: 640, height: 400)))
        let candidate = line.fit(requested: goals, landed: landed)
        let fitted = try #require(candidate)
        #expect(fitted == [rect(0, 670), rect(680, 640), rect(1330, 640)])
        #expect(line.fit(requested: fitted, landed: fitted) == fitted)
    }

    @Test func aConstrainedColumnUsesTheConfiguredHeight() throws {
        func slot(_ y: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: 0, y: y, width: 800, height: height)
        }
        let goals = [slot(0, 410), slot(420, 410), slot(840, 410)]
        let landed = [slot(0, 430), goals[1], goals[2]]
        var line = try #require(SplitLinePlacement(goals: goals, minimumSize: CGSize(width: 640, height: 400)))
        #expect(line.fit(requested: goals, landed: landed) == [slot(0, 430), slot(440, 400), slot(850, 400)])
    }

    @Test func aFixedSizeAppCannotLowerTheConfiguredFloor() throws {
        let goals = [rect(0, 650), rect(660, 650)]
        let minimum = CGSize(width: 640, height: 400)
        var tooSmall = try #require(SplitLinePlacement(goals: goals, minimumSize: minimum))
        #expect(tooSmall.fit(requested: goals, landed: [rect(0, 630), goals[1]]) == nil)

        var rounded = try #require(SplitLinePlacement(goals: goals, minimumSize: minimum))
        #expect(rounded.fit(requested: goals, landed: [rect(0, 639), goals[1]])
                == [rect(0, 640), rect(650, 660)])
    }

    @Test func readbackChecksOuterMarginsAndPreservesTheRequestedSeamSpacing() throws {
        let goals = [rect(330, 300), rect(10, 300), rect(640, 250)]
        let line = try #require(SplitLinePlacement(goals: goals))
        // The seams shift to accommodate actual sizes while retaining the saved 20- and 10-point gaps.
        let fitted = [rect(430, 280), rect(10, 400), rect(720, 170)]
        #expect(line.unfittedIndices(landed: fitted).isEmpty)
        #expect(line.unfittedIndices(landed: [rect(490, 220), fitted[1], fitted[2]]) == [0, 1])
        #expect(line.unfittedIndices(landed: [fitted[0], rect(40, 370), rect(720, 130)]) == [1, 2])
        #expect(line.unfittedIndices(landed: [fitted[0], rect(11, 398), rect(721, 168)]).isEmpty)
    }

    @Test func unsatisfiableMinimumsAndGridLayoutsDoNotProduceOverlappingPlans() throws {
        let goals = [rect(0, 300), rect(300, 300)]
        var line = try #require(SplitLinePlacement(goals: goals))
        #expect(line.fit(requested: goals, landed: [rect(0, 350), rect(250, 350)]) == nil)
        #expect(SplitLinePlacement(goals: goals + [goals[0].offsetBy(dx: 0, dy: 810)]) == nil)
    }
}
