import CoreGraphics

/// Where a snapped window really ended up, in words. Read from the frame it landed on, not the one it was sent to, so an
/// app that kept its own size is described honestly.
public enum SnapPosition {
    /// Completes "Your window …", starting with "is" or "fills". `frame` and `usable` are AppKit coordinates (y grows upwards).
    public static func phrase(for frame: CGRect, in usable: CGRect) -> String {
        guard usable.width > 0, usable.height > 0 else { return inPlace }
        let slackX = usable.width * 0.04, slackY = usable.height * 0.04
        let left = abs(frame.minX - usable.minX) <= slackX, right = abs(frame.maxX - usable.maxX) <= slackX
        let bottom = abs(frame.minY - usable.minY) <= slackY, top = abs(frame.maxY - usable.maxY) <= slackY
        let midX = abs(frame.midX - usable.midX) <= slackX, midY = abs(frame.midY - usable.midY) <= slackY
        // A window an app keeps a little short of the edge still reads as full height or width.
        let tall = frame.height >= usable.height * 0.9, wide = frame.width >= usable.width * 0.9
        if tall, wide { return "fills the screen" }
        if tall { return left ? "is on the left" : right ? "is on the right" : midX ? middle : inPlace }
        if wide { return top ? "is at the top" : bottom ? "is at the bottom" : midY ? middle : inPlace }
        switch (left, right, top, bottom) {
        case (true, false, true, false): return "is in the top left corner"
        case (false, true, true, false): return "is in the top right corner"
        case (true, false, false, true): return "is in the bottom left corner"
        case (false, true, false, true): return "is in the bottom right corner"
        case (true, false, _, _): return "is on the left"
        case (false, true, _, _): return "is on the right"
        case (_, _, true, false): return "is at the top"
        case (_, _, false, true): return "is at the bottom"
        default: return midX && midY ? middle : inPlace
        }
    }

    private static let middle = "is in the middle"
    /// For the second of five columns, say: true, and shorter than counting them.
    private static let inPlace = "is in place"
}
