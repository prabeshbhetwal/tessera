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
