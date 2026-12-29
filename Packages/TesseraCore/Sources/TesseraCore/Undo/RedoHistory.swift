/// The steps Undo has taken back, for Redo to put back: the one undone last goes first. Any new move clears them all, so
/// Redo never lands on top of newer work.
public struct RedoHistory<Window: Hashable, Move, Changes> {
    public struct Step {
        /// Never reused, so late changes can't reach another step (see `attach`).
        public let id: Int
        public let moves: [(window: Window, move: Move)]
        public fileprivate(set) var changes: Changes?
    }

    private var steps: [Step] = []
    private var lastID = 0
    private let limit: Int
    /// Goes up with every new move, so an Undo or Redo still at work can tell that one was made meanwhile.
    public private(set) var era = 0

    /// Keeps the latest `limit` steps, as many as Undo does.
    public init(limit: Int) { self.limit = limit }

    public var isEmpty: Bool { steps.isEmpty }
    /// The step the next Redo puts back.
    public var next: Step? { steps.last }

    /// Something new has moved a window.
    public mutating func clear() {
        era += 1
        steps = []
    }

    /// Adds what an Undo that began in `era` took back. Nil, and nothing kept, when a new move has been made since.
    @discardableResult
    public mutating func push(_ moves: [(window: Window, move: Move)], changes: Changes?, since era: Int) -> Int? {
        guard era == self.era, !moves.isEmpty else { return nil }
        lastID += 1
        steps.append(Step(id: lastID, moves: moves, changes: changes))
        if steps.count > limit { steps.removeFirst(steps.count - limit) }
        return lastID
    }

    public mutating func pop() -> Step? { steps.popLast() }

    /// What the step changed besides windows, known only once Undo has taken those changes back.
    public mutating func attach(_ changes: Changes, to id: Int) {
        guard let index = steps.lastIndex(where: { $0.id == id }) else { return }
        steps[index].changes = changes
    }

    /// Each window's move in the step that Redo reaches first. The Undo behind it was the last to place that window, so
    /// one that no longer stands there has been moved by something else.
    public var latestMoves: [(window: Window, move: Move)] {
        var seen = Set<Window>()
        return steps.reversed().flatMap(\.moves).filter { seen.insert($0.window).inserted }
    }
}
