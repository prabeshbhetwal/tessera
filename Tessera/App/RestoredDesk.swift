import os

/// Where Restore My Desk has got to in its history. It counts only until a window moves any other way.
struct RestoredDesk: Equatable {
    /// `SavedDesk.id`
    let id: String
    /// A window refused its place, so the next press tries this desk once more before going further back.
    let triesAgain: Bool
    /// `MoveCount.value` as that press began.
    let moves: Int
}

extension SettingsModel {
    /// `nil` once anything but Restore My Desk has moved a window: a command, Undo, automatic tiling, the person or macOS.
    func restoredDesk(_ moves: MoveCount) -> RestoredDesk? { restoredDesk.flatMap { $0.moves == moves.value ? $0 : nil } }
}

/// How often windows have moved, other than by Restore My Desk. `WindowService` counts every move it makes in one place.
final class MoveCount: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var value: Int { count.withLock { $0 } }
    func add() { count.withLock { $0 += 1 } }
}
