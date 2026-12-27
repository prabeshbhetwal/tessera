import os

/// Settles, once, whether a command can still be called off. A timeout stops only a command that has changed nothing.
/// One that has begun moving windows or writing settings runs to its own end, so nothing is left half done.
final class CommandCommit: Sendable {
    @TaskLocal static var current: CommandCommit?

    private enum State { case pending, committed, cancelled }
    private let state = OSAllocatedUnfairLock(initialState: State.pending)

    /// Call right before the first change. False when the command was already called off: change nothing.
    func begin() -> Bool {
        state.withLock {
            if $0 == .pending { $0 = .committed }
            return $0 == .committed
        }
    }

    /// True when the command is called off and can no longer change anything; false when it has already begun to.
    func cancel() -> Bool {
        state.withLock {
            if $0 == .pending { $0 = .cancelled }
            return $0 == .cancelled
        }
    }
}
