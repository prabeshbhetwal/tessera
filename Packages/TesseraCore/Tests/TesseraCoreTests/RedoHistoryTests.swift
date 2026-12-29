import Testing
@testable import TesseraCore

@Suite struct RedoHistoryTests {
    private typealias History = RedoHistory<String, Int, String>

    private func history(_ steps: [[(window: String, move: Int)]], limit: Int = 20) -> History {
        var history = History(limit: limit)
        for step in steps { history.push(step, changes: nil, since: history.era) }
        return history
    }

    @Test func theLastStepUndoneIsRedoneFirst() {
        var history = history([[("a", 1)], [("a", 2), ("b", 2)]])
        #expect(history.next?.moves.map(\.move) == [2, 2])
        #expect(history.pop()?.moves.map(\.window) == ["a", "b"])
        #expect(history.pop()?.moves.map(\.move) == [1])
        #expect(history.pop() == nil && history.isEmpty)
    }

    @Test func aNewMoveClearsEveryStep() {
        var history = history([[("a", 1)], [("b", 2)]])
        history.clear()
        #expect(history.isEmpty && history.next == nil && history.latestMoves.isEmpty)
    }

    /// An Undo still moving windows when a new move starts must not leave a step on top of it.
    @Test func anUndoThatANewMoveOvertookKeepsNothing() {
        var history = history([])
        let era = history.era
        history.clear()
        let id = history.push([("a", 1)], changes: nil, since: era)
        #expect(id == nil && history.isEmpty)
    }

    @Test func keepsTheLatestStepsUpToTheLimit() {
        var history = history((1...5).map { [("a", $0)] }, limit: 3)
        #expect(history.latestMoves.map(\.move) == [5])
        var redone: [Int] = []
        while let step = history.pop() { redone += step.moves.map(\.move) }
        #expect(redone == [5, 4, 3])
    }

    @Test func aStepThatMovedNothingIsNotKept() {
        #expect(history([[]]).isEmpty)
    }

    @Test func lateChangesReachOnlyTheirOwnStep() throws {
        var history = history([[("a", 1)], [("a", 2)]])
        let gone = try #require(history.pop()?.id)
        let id = history.push([("a", 3)], changes: nil, since: history.era)
        let kept = try #require(id)
        history.attach("late", to: gone)
        #expect(history.next?.changes == nil)
        history.attach("split", to: kept)
        #expect(history.pop()?.changes == "split")
        #expect(history.next?.changes == nil)
    }

    /// The Undo made last placed each window where it stands.
    @Test func eachWindowIsJudgedByItsLatestUndo() {
        let latest = history([[("a", 1), ("b", 1)], [("a", 2)]]).latestMoves
        #expect(latest.count == 2)
        #expect(latest.first { $0.window == "a" }?.move == 2)
        #expect(latest.first { $0.window == "b" }?.move == 1)
    }
}
