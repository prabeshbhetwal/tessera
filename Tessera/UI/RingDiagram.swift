import CoreGraphics
import Foundation
import TesseraCore

/// Direction hit testing for the Settings editor in SwiftUI coordinates.
enum RingDiagram {
    struct Layout {
        let side: CGFloat
        let zoom: CGFloat
        let innerHitRadius: CGFloat
        let outerHitRadius: CGFloat

        var centre: CGPoint { CGPoint(x: side / 2, y: side / 2) }
    }

    static func layout(for size: CGSize, ring: RingSettings, includesBoundary: Bool = false) -> Layout? {
        let fit = min(size.width, size.height)
        guard fit.isFinite, fit > 0, ring.radius.isFinite, ring.radius > 0 else { return nil }
        let orbit = RingGeometry.orbitRadius(ring)
        let boundary = includesBoundary && ring.showBoundary && ring.directions && ring.pointing ? ring.flickDistance : 0
        let side = 2 * (max(orbit, boundary) + 8)
        let zoom = fit / side
        // Leave a clear centre and keep room on either side of each glyph, through the outside of the orbit stroke.
        return Layout(side: side, zoom: zoom, innerHitRadius: ring.radius * 0.55 * zoom, outerHitRadius: (orbit + 4) * zoom)
    }

    /// Wedge index in the drawn dial's annulus (view coordinates, y down).
    static func wedge(at point: CGPoint, size: CGSize, ring: RingSettings, includesBoundary: Bool = false) -> Int? {
        guard let layout = layout(for: size, ring: ring, includesBoundary: includesBoundary) else { return nil }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let dx = point.x - center.x, dy = center.y - point.y
        let distance = hypot(dx, dy)
        guard distance >= layout.innerHitRadius, distance <= layout.outerHitRadius else { return nil }
        let deg = atan2(dx, dy) * 180 / .pi
        let shifted = ((deg + 22.5).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return min(Int(shifted / 45), 7)
    }
}
