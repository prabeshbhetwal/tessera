import AppKit
import TesseraCore

/// Display geometry for placing and undoing moves, in AX (top-left origin) coordinates. Kept apart from
/// `WindowService.swift` for its line limit; it uses no actor state.
extension WindowService {
    /// Bounds of the display holding `goal`'s centre, or the main display.
    static func displayBounds(for goal: CGRect) -> CGRect {
        var display: CGDirectDisplayID = 0
        var count: UInt32 = 0
        let centre = CGPoint(x: goal.midX, y: goal.midY)
        let found = CGGetDisplaysWithPoint(centre, 1, &display, &count) == .success && count > 0
        return CGDisplayBounds(found ? display : CGMainDisplayID())
    }

    /// Equal within 2 pt on every edge: what an app reports back after a write it honoured.
    static func matches(_ a: CGRect, _ b: CGRect) -> Bool {
        max(abs(a.minX - b.minX), abs(a.maxX - b.maxX), abs(a.minY - b.minY), abs(a.maxY - b.maxY)) <= 2
    }

    /// True when a window that landed at `actual` is neither where `goal` starts nor anchored to its targeted edges at
    /// the size the app kept.
    static func strayed(_ actual: CGRect, from goal: CGRect, display: CGRect) -> Bool {
        let anchored = WindowRecovery.anchoredOrigin(goal: goal, size: actual.size, display: display)
        return [goal.origin, anchored].allSatisfy { max(abs(actual.minX - $0.x), abs(actual.minY - $0.y)) > 2 }
    }

    /// False for a window that acknowledged a move to `goal` but never left `start`, or was resized and left somewhere
    /// else. `anchored` is where the size its app kept belongs.
    static func isPlaced(_ actual: CGRect, from start: CGRect, goal: CGRect, anchored: CGPoint, display: CGRect) -> Bool {
        let unmoved = matches(actual, start) && !matches(start, goal)
            && max(abs(actual.minX - anchored.x), abs(actual.minY - anchored.y)) > 2
        return !unmoved && !strayed(actual, from: goal, display: display)
    }
}
