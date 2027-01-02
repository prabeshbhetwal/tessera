import CoreGraphics

/// Retains physical motion that macOS clips at display edges. Coordinates and deltas both use y-up points.
public struct GesturePointer: Sendable {
    /// Display edges shared with an adjacent screen where macOS does not clip the pointer.
    public struct OpenEdges: OptionSet, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let minX = Self(rawValue: 1 << 0)
        public static let maxX = Self(rawValue: 1 << 1)
        public static let minY = Self(rawValue: 1 << 2)
        public static let maxY = Self(rawValue: 1 << 3)
    }

    private var previous: CGPoint
    private var offset = CGSize.zero
    private var scale = CGSize(width: 1, height: 1)

    public init(origin: CGPoint) { previous = origin }

    public mutating func move(to point: CGPoint, delta: CGSize, bounds: CGRect, openEdges: OpenEdges = []) -> CGPoint {
        Self.update(point.x, from: previous.x, delta: delta.width, min: bounds.minX, max: bounds.maxX,
                    clipLower: !openEdges.contains(.minX), clipUpper: !openEdges.contains(.maxX),
                    offset: &offset.width, scale: &scale.width)
        Self.update(point.y, from: previous.y, delta: delta.height, min: bounds.minY, max: bounds.maxY,
                    clipLower: !openEdges.contains(.minY), clipUpper: !openEdges.contains(.maxY),
                    offset: &offset.height, scale: &scale.height)
        previous = point
        return translated(point)
    }

    private static func update(_ point: CGFloat, from previous: CGFloat, delta: CGFloat, min lower: CGFloat,
                               max upper: CGFloat, clipLower: Bool, clipUpper: Bool,
                               offset: inout CGFloat, scale: inout CGFloat) {
        guard delta.isFinite else { return }
        let actual = point - previous
        let clipped = (clipLower && point <= lower + 1 && delta < 0) || (clipUpper && point >= upper - 1 && delta > 0)
        if clipped {
            let missing = delta * scale - actual
            // Near an edge the OS may still report all of the travel. Never invent reverse overshoot.
            if missing.sign == delta.sign { offset += missing }
            return
        }
        let virtual = point + offset
        // Preserve the reverse travel needed to bring a flick back through the edge. Recover the offset
        // gradually once the virtual pointer is back in display space, without a jump on re-entry.
        if offset < 0, actual > 0, previous + offset >= lower {
            offset += min(-offset, actual * 0.5, (virtual - lower) * 0.5)
        } else if offset > 0, actual < 0, previous + offset <= upper {
            offset -= min(offset, -actual * 0.5, (upper - virtual) * 0.5)
        }
        if offset == 0, abs(delta) >= 2, actual.sign == delta.sign {
            let sample = abs(actual / delta)
            if (0.25...8).contains(sample) { scale += (sample - scale) * 0.25 }
        }
    }

    /// Use the same virtual position for clicks without treating them as motion samples.
    public func translated(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x + offset.width, y: point.y + offset.height)
    }
}
