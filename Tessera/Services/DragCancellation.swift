import os

/// Counts the things that end a drag: Esc, the Ring opening, a lock or sleep. Bumped on the thread they happen on, so a
/// release that follows closely can tell it was cancelled first, however the two reach the drag's own thread.
final class DragCancellation: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var value: Int { count.withLock { $0 } }
    func bump() { count.withLock { $0 += 1 } }
}

/// Decides, once, whether a drop goes ahead: either its first write begins, or something newer calls it off first.
final class DropGate: Sendable {
    private enum State { case waiting, begun, off }
    private let state = OSAllocatedUnfairLock(initialState: State.waiting)
    /// Esc or the Ring, which can come before the main thread has heard of them.
    private let isCancelled: @Sendable () -> Bool

    init(isCancelled: @escaping @Sendable () -> Bool = { false }) { self.isCancelled = isCancelled }

    /// Asked on a window's write lane, right before a first write.
    func begin() -> Bool { settle(.begun) == .begun }
    var isOff: Bool { settle(.waiting) == .off }
    /// True when this call is what stopped it.
    @discardableResult func callOff() -> Bool {
        state.withLock { state in
            guard state == .waiting else { return false }
            state = .off
            return !isCancelled()
        }
    }

    private func settle(_ next: State) -> State {
        state.withLock { state in
            if state == .waiting { state = isCancelled() ? .off : next }
            return state
        }
    }
}
