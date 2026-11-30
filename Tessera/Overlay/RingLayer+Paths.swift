import CoreGraphics
import TesseraCore

extension RingLayer {
    // MARK: - Geometry shared with the Settings diagram

    /// One icon per wedge, centred on the ring: a screen with its layout filled in, or an arrow pointing the
    /// wedge's way (`ring.iconStyle`). Nil when the ring is too thin to fit one.
    nonisolated static func glyphPaths(ring: RingSettings, center: CGPoint, aspect: CGFloat, only index: Int? = nil) -> (outlines: CGPath, fills: CGPath)? {
        let height = RingGeometry.glyphRect(index: 0, center: center, ring: ring, aspect: aspect).height
        guard height >= 5 else { return nil }
        if ring.iconStyle == .arrows { return arrowPaths(ring: ring, center: center, size: height * 1.15, only: index) }
        let outlines = CGMutablePath()
        let fills = CGMutablePath()
        for (i, action) in ring.wedges.prefix(8).enumerated() {
            if let index, i != index { continue }
            let screen = RingGeometry.glyphRect(index: i, center: center, ring: ring, aspect: aspect)
            outlines.addRoundedRect(in: screen.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 1.5, cornerHeight: 1.5)
            let u = unitRect(action)
            let inner = screen.insetBy(dx: 2, dy: 2)
            let cell = CGRect(x: inner.minX + u.minX * inner.width, y: inner.minY + u.minY * inner.height,
                              width: u.width * inner.width, height: u.height * inner.height)
            fills.addRoundedRect(in: cell, cornerWidth: 0.75, cornerHeight: 0.75)
        }
        return (outlines, fills)
    }

    /// An outward arrow per wedge: a shaft and a two-line head, stroked like the screen outlines.
    nonisolated private static func arrowPaths(ring: RingSettings, center: CGPoint, size: CGFloat, only index: Int?) -> (outlines: CGPath, fills: CGPath) {
        let path = CGMutablePath()
        for i in 0..<8 {
            if let index, i != index { continue }
            let angle = CGFloat.pi / 2 - CGFloat(i) * .pi / 4
            let d = CGPoint(x: cos(angle), y: sin(angle))
            let glyph = RingGeometry.glyphRect(index: i, center: center, ring: ring, aspect: 1.6)
            let mid = CGPoint(x: glyph.midX, y: glyph.midY)
            let tail = CGPoint(x: mid.x - d.x * size / 2, y: mid.y - d.y * size / 2)
            let tip = CGPoint(x: mid.x + d.x * size / 2, y: mid.y + d.y * size / 2)
            path.move(to: tail)
            path.addLine(to: tip)
            for turn in [CGFloat.pi * 0.78, -CGFloat.pi * 0.78] {
                let a = angle + turn
                path.move(to: tip)
                path.addLine(to: CGPoint(x: tip.x + cos(a) * size * 0.45, y: tip.y + sin(a) * size * 0.45))
            }
        }
        return (path, CGMutablePath())
    }

    /// The action's share of the screen in a unit square, y up.
    nonisolated static func unitRect(_ action: WindowAction) -> CGRect {
        switch action {
        case .maximize: CGRect(x: 0, y: 0, width: 1, height: 1)
        case .center: CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.6)
        case .leftHalf: CGRect(x: 0, y: 0, width: 0.5, height: 1)
        case .rightHalf: CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        case .topHalf: CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        case .bottomHalf: CGRect(x: 0, y: 0, width: 1, height: 0.5)
        case .topLeftQuarter: CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
        case .topRightQuarter: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        case .bottomLeftQuarter: CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        case .bottomRightQuarter: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        }
    }

    /// Compatibility geometry for the onboarding direction sketch.
    nonisolated static func wedgePath(index: Int, center: CGPoint, inner: CGFloat, outer: CGFloat) -> CGPath {
        var ring = RingSettings.default
        ring.radius = Double((inner + outer) / 2)
        ring.thickness = Double(max(1, outer - inner))
        return RingGeometry.tilePath(index: index, center: center, ring: ring)
    }
}
