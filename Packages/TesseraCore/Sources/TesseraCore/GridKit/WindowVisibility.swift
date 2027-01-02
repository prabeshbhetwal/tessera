import CoreGraphics

/// Selects windows with exposed content, in front-to-back order. Several foreground windows can jointly cover one.
public enum WindowVisibility {
    /// Bounds worst-case fragment splitting when dozens of overlapping windows stack on top of one another.
    private static let maxPieces = 256

    public static func exposedIndices(_ frames: [CGRect]) -> [Int] {
        var covering: [CGRect] = []
        covering.reserveCapacity(frames.count)
        var exposed: [Int] = []
        var pieces: [CGRect] = []
        var nextPieces: [CGRect] = []

        for (index, frame) in frames.enumerated() {
            if frame.width > 1 && frame.height > 1 {
                pieces.removeAll(keepingCapacity: true)
                pieces.append(frame)
                for cover in covering {
                    guard cover.intersects(frame) else { continue }
                    if cover.contains(frame) {
                        pieces.removeAll(keepingCapacity: true)
                        break
                    }
                    nextPieces.removeAll(keepingCapacity: true)
                    for piece in pieces {
                        subtract(cover, from: piece, into: &nextPieces)
                        // Keep a bounded subset of actual fragments. Every remaining cover still
                        // has to be subtracted before any fragment is evidence of exposure.
                        if nextPieces.count >= maxPieces { break }
                    }
                    swap(&pieces, &nextPieces)
                    if pieces.isEmpty { break }
                }
                if !pieces.isEmpty { exposed.append(index) }
            }
            covering.append(frame)
        }
        return exposed
    }

    /// Resizable windows, front to back. The default includes exposed windows and `forced` members, such as a
    /// split's own windows. A fixed-size window can cover the ones behind it and is never selected.
    public static func selectedIndices(_ frames: [CGRect], resizable: [Bool], forced: [Bool],
                                       includeCovered: Bool = false) -> [Int] {
        if includeCovered { return frames.indices.filter { resizable[$0] } }
        let exposed = Set(exposedIndices(frames))
        return frames.indices.filter { resizable[$0] && (exposed.contains($0) || forced[$0]) }
    }

    private static func subtract(_ cover: CGRect, from rect: CGRect, into output: inout [CGRect]) {
        let intersection = rect.intersection(cover)
        guard !intersection.isNull, !intersection.isEmpty else {
            output.append(rect)
            return
        }
        let leftWidth = intersection.minX - rect.minX
        if leftWidth > 1 && rect.height > 1 {
            output.append(CGRect(x: rect.minX, y: rect.minY, width: leftWidth, height: rect.height))
        }
        let rightWidth = rect.maxX - intersection.maxX
        if rightWidth > 1 && rect.height > 1 {
            output.append(CGRect(x: intersection.maxX, y: rect.minY, width: rightWidth, height: rect.height))
        }
        let bottomHeight = intersection.minY - rect.minY
        if intersection.width > 1 && bottomHeight > 1 {
            output.append(CGRect(x: intersection.minX, y: rect.minY, width: intersection.width, height: bottomHeight))
        }
        let topHeight = rect.maxY - intersection.maxY
        if intersection.width > 1 && topHeight > 1 {
            output.append(CGRect(x: intersection.minX, y: intersection.maxY, width: intersection.width, height: topHeight))
        }
    }
}
