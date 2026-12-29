import CoreGraphics
import os
import TesseraCore

/// Where Restore My Desk has got to in its history. It counts only until a window moves any other way.
struct RestoredDesk: Equatable {
    /// `SavedDesk.id`
    let id: String
    /// A window refused its place, so the next press tries this desk once more before going further back.
    let triesAgain: Bool
    /// `MoveCount.value` as that press began.
    let moves: Int
    /// Where that press left each of its windows, and where it was sending it: an app can take a moment longer to get there.
    var left: [OpenWindow.Identity: [CGRect]] = [:]

    /// One of them is somewhere else in `open`. A drag shows here before `WindowDragWatch` has heard how it ended, or if it
    /// was over too soon to notice.
    func hasMoved(in open: [OpenWindow]) -> Bool {
        open.contains { window in
            guard let left = window.identity.flatMap({ left[$0] }) else { return false }
            return !left.contains { WindowPlace.matches($0, window.frame) }
        }
    }
}

extension SettingsModel {
    /// `nil` once anything but Restore My Desk has moved a window: a command, Undo, automatic tiling, the person or macOS.
    /// `open` are the windows as a press has just found them.
    func restoredDesk(_ moves: MoveCount, seeing open: [OpenWindow] = []) -> RestoredDesk? {
        restoredDesk.flatMap { $0.moves == moves.value && !$0.hasMoved(in: open) ? $0 : nil }
    }
}

/// How often windows have moved, other than by Restore My Desk. `WindowService` counts every move it makes in one place.
final class MoveCount: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var value: Int { count.withLock { $0 } }
    func add() { count.withLock { $0 += 1 } }
}
