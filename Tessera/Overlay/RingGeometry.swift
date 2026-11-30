import CoreGraphics
import TesseraCore

/// Icon positions follow the gesture directions; no enclosing tiles or circular band are drawn.
enum RingGeometry {
    static func tileRect(index: Int, center: CGPoint, ring: RingSettings) -> CGRect {
        let radius = CGFloat(ring.radius)
        let width = min(max(CGFloat(ring.thickness) * 1.55, 16), radius * 0.68)
        let height = min(max(CGFloat(ring.thickness) * 1.4, 14), radius * 0.62)
        let angle = CGFloat.pi / 2 - CGFloat(index) * .pi / 4
        return CGRect(x: center.x + cos(angle) * radius - width / 2,
                      y: center.y + sin(angle) * radius - height / 2, width: width, height: height)
    }

    static func tilePath(index: Int, center: CGPoint, ring: RingSettings) -> CGPath {
        let rect = glyphRect(index: index, center: center, ring: ring, aspect: 1.6).insetBy(dx: 0.5, dy: 0.5)
        let corner = min(rect.height * 0.16, 1.5)
        return CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
    }

    static func path(center: CGPoint, ring: RingSettings) -> CGPath {
        let path = CGMutablePath()
        for index in 0..<8 { path.addPath(tilePath(index: index, center: center, ring: ring)) }
        return path
    }

    static func extent(_ ring: RingSettings) -> CGFloat {
        let rect = glyphRect(index: 0, center: .zero, ring: ring, aspect: 1.6)
        return hypot(rect.maxX, rect.maxY)
    }

    static func orbitRadius(_ ring: RingSettings) -> CGFloat {
        let growth = (RingMotion.maximumScale - 1) / 2
        var furthest: CGFloat = 0
        for index in 0..<RingMotion.count {
            let glyph = glyphRect(index: index, center: .zero, ring: ring, aspect: 1.6)
            let angle = .pi / 2 - CGFloat(index) * .pi / 4
            let lifted = glyph.insetBy(dx: -growth * glyph.width, dy: -growth * glyph.height)
                .offsetBy(dx: cos(angle) * RingMotion.maximumLift, dy: sin(angle) * RingMotion.maximumLift)
            furthest = max(furthest, hypot(max(abs(lifted.minX), abs(lifted.maxX)), max(abs(lifted.minY), abs(lifted.maxY))))
        }
        return max(furthest + 5, CGFloat(ring.radius + min(33, ring.radius * 0.42)))
    }

    static func glyphRect(index: Int, center: CGPoint, ring: RingSettings, aspect: CGFloat) -> CGRect {
        let tile = tileRect(index: index, center: center, ring: ring)
        let height = tile.height * 0.57
        let width = min(height * min(max(aspect, 1.2), 1.7), tile.width - 5)
        return CGRect(x: tile.midX - width / 2, y: tile.midY - height / 2, width: width, height: height)
    }
}
