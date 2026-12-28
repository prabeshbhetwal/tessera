import CoreGraphics

extension SplitReflow {
    /// `frames`, except that an edge dragged past the room its neighbours have comes back to where they still fit, so a
    /// resize never leaves windows overlapping. The changed window's own frame is then part of the answer.
    ///
    /// Nil as for `frames` otherwise: a window moved as a whole, or a group that already overlapped, is left as it is.
    public static func framesWithinLimits(before: [CGRect], after: [CGRect], usable: CGRect, gap: Double) -> [CGRect]? {
        switch follow(before: before, after: after, usable: usable, gap: gap) {
        case .followed(let frames): return frames
        case .nothingToFollow: return nil
        case .blocked: break
        }
        guard !stacked(before), let anchor = before.indices.first(where: { !moved(from: before[$0], to: after[$0]).isEmpty })
        else { return nil }
        let sides = moved(from: before[anchor], to: after[anchor])
        guard !sides.contains(where: { sides.contains($0.opposite) }) else { return nil }

        func fits(_ frame: CGRect) -> Bool {
            var trial = before
            trial[anchor] = frame
            if case .blocked = follow(before: before, after: trial, usable: usable, gap: gap) { return false }
            return true
        }
        var fitted = before[anchor]
        for side in sides {
            var full = fitted
            _ = side.set(&full, to: side.value(after[anchor]))
            if fits(full) { fitted = full; continue }
            // The furthest whole point towards the drag that leaves every neighbour its minimum.
            let start = side.value(fitted), distance = side.value(after[anchor]) - start
            var (reach, limit) = (0.0, abs(distance).rounded(.down))
            while limit - reach >= 1 {
                let middle = ((reach + limit) / 2).rounded(.up)
                var trial = fitted
                _ = side.set(&trial, to: start + (distance < 0 ? -middle : middle))
                if fits(trial) { reach = middle } else { limit = middle - 1 }
            }
            // An edge this close hasn't moved, so nothing was measured for it.
            if reach <= stillness { reach = 0 }
            _ = side.set(&fitted, to: start + (distance < 0 ? -reach : reach))
        }
        var result = before
        result[anchor] = fitted
        return frames(before: before, after: result, usable: usable, gap: gap) ?? result
    }

    private static func moved(from before: CGRect, to after: CGRect) -> [Side] {
        Side.allCases.filter { abs($0.value(before) - $0.value(after)) > stillness }
    }
}
