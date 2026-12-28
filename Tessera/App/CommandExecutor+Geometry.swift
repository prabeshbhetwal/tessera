import AppKit
import TesseraCore

/// Frame arithmetic behind Move to Display and frame comparison. Kept apart from `CommandExecutor.swift` for its line limit.
extension CommandExecutor {
    static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        edgeDistance(a, b) <= 1
    }

    private static func edgeDistance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        max(abs(a.minX - b.minX), abs(a.maxX - b.maxX), abs(a.minY - b.minY), abs(a.maxY - b.maxY))
    }

    /// The grid span whose frame is closest to `frame`, if within `tolerance` on every edge.
    // ponytail: brute force over every span × band (≤ 8 columns → ≤ 108 frames); fine per keypress.
    static func nearestSpan(to frame: CGRect, on display: DisplayContext, tolerance: CGFloat = 10) -> ColumnSpan? {
        let n = max(display.profile.columns, 1)
        var best: (span: ColumnSpan, distance: CGFloat)?
        for lo in 0..<n {
            for hi in lo..<n {
                for band in [Band.full, .top, .bottom] {
                    let span = ColumnSpan(columns: lo...hi, band: band)
                    let d = edgeDistance(GridGeometry.frame(for: span, display: display), frame)
                    if d < (best?.distance ?? .infinity) { best = (span, d) }
                }
            }
        }
        guard let best, best.distance <= tolerance else { return nil }
        return best.span
    }

    static func scale(_ frame: CGRect, from a: CGRect, to b: CGRect) -> CGRect {
        guard a.width > 0, a.height > 0 else { return CGRect(origin: b.origin, size: frame.size) }
        let sx = b.width / a.width, sy = b.height / a.height
        return CGRect(x: b.minX + (frame.minX - a.minX) * sx, y: b.minY + (frame.minY - a.minY) * sy,
                      width: frame.width * sx, height: frame.height * sy)
    }
}
