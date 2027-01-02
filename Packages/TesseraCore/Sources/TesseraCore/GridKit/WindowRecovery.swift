import CoreGraphics

/// Keeps a remembered frame reachable when its display has disconnected, while preserving intentional placements.
public enum WindowRecovery {
    public static func frame(_ stored: CGRect, displays: [CGRect]) -> CGRect {
        guard isUsable(stored) else { return stored }
        let displays = displays.filter(isUsable)
        // AX uses a top-left origin. A visible sliver of window content does not help move it.
        let titleBand = CGRect(x: stored.minX, y: stored.minY, width: stored.width, height: min(24, stored.height))
        guard !displays.contains(where: { display in
            let visible = display.intersection(titleBand)
            return !visible.isNull && visible.width >= min(48, titleBand.width) && visible.height >= min(12, titleBand.height)
        }), let display = displays.min(by: {
            // Prefer a nearby edge to the centre of an unfamiliar display.
            distance(from: titleBand.origin, to: $0) < distance(from: titleBand.origin, to: $1)
        }) else { return stored }
        return fitting(stored, in: display)
    }

    /// Fits an existing rectangle inside a usable display in either coordinate system.
    public static func fitting(_ stored: CGRect, in display: CGRect) -> CGRect {
        guard isUsable(stored), isUsable(display) else { return stored }
        let size = CGSize(width: min(stored.width, display.width), height: min(stored.height, display.height))
        return CGRect(x: min(max(stored.minX, display.minX), display.maxX - size.width),
                      y: min(max(stored.minY, display.minY), display.maxY - size.height),
                      width: size.width, height: size.height)
    }

    private static func distance(from point: CGPoint, to display: CGRect) -> CGFloat {
        hypot(point.x - min(max(point.x, display.minX), display.maxX),
              point.y - min(max(point.y, display.minY), display.maxY))
    }

    static func isUsable(_ frame: CGRect) -> Bool {
        frame.origin.x.isFinite && frame.origin.y.isFinite && frame.size.width > 0 && frame.size.height > 0
            && frame.maxX.isFinite && frame.maxY.isFinite
    }

    /// Where a window that kept its own `size` (a minimum size, or it refuses resizing) goes so it still hugs the edges
    /// it was aimed at: the right edge when `goal` sits nearer its display's right than its left, the bottom edge when
    /// nearer the bottom than the top. Top-left origin coordinates (AX), as are `goal` and `display`.
    public static func anchoredOrigin(goal: CGRect, size: CGSize, display: CGRect) -> CGPoint {
        let x = display.maxX - goal.maxX < goal.minX - display.minX
            ? max(display.minX, goal.maxX - size.width)
            : max(display.minX, min(goal.minX, display.maxX - size.width))
        let y = display.maxY - goal.maxY < goal.minY - display.minY
            ? max(display.minY, goal.maxY - size.height)
            : max(display.minY, min(goal.minY, display.maxY - size.height))
        return CGPoint(x: x, y: y)
    }
}
