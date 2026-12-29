/// What a move did, noted by the move itself: a look afterwards could find a later move of the same window.
public struct MoveReceipt: Equatable, Sendable {
    /// False when the window was in place already.
    public var moved: Bool
    /// Undoes exactly this move.
    public var undoMarker: Int?

    public init(moved: Bool = false, undoMarker: Int? = nil) {
        self.moved = moved
        self.undoMarker = undoMarker
    }
}
