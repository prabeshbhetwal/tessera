import os

/// Counts the things that end a drag: Esc, the Ring opening, a lock or sleep. Bumped on the thread they happen on, so a
/// release that follows closely can tell it was cancelled first, however the two reach the drag's own thread.
final class DragCancellation: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var value: Int { count.withLock { $0 } }
    func bump() { count.withLock { $0 += 1 } }
}
