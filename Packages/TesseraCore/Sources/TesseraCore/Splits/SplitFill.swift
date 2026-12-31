import CoreGraphics

/// When a window of a tiled group closes, the windows beside the space it leaves grow into it, so the display stays
/// covered. Coordinates are AppKit orientation, as everywhere in `Splits`.
public enum SplitFill {
    /// Seed a fresh row in screen order with each survivor's current size, capped to its slot. This leaves any
    /// vacated space available to the size preference allocator even when the original frames overlap.
    public static func startingFrames(_ frames: [CGRect], in slots: [CGRect], portrait: Bool) -> [CGRect] {
        zip(frames, slots).map { current, slot in
            var seed = slot
            if portrait {
                seed.size.height = min(current.height, slot.height)
                seed.origin.y = slot.maxY - seed.height
            } else {
                seed.size.width = min(current.width, slot.width)
            }
            return seed
        }
    }

    /// Every window's frame, in input order, once the windows on one side of `hole` (the closed window's frame) have
    /// grown across it. `frames` are the windows left on the display, most recently used first: of the sides whose
    /// windows can cover the hole, the one holding the most recently used window wins. A side can cover the hole when
    /// the windows facing it (within `gap` plus a little) all sit within the hole's extent across the axis and
    /// together span it, as one window beside a closed one, or a column of windows beside a closed column.
    ///
    /// When nothing sits right beside the hole on any side, the nearest windows across empty space on a side cover it
    /// and that space too (a window that landed short of its place, as a fixed-width app does, left a hole beside it).
    ///
    /// Nil when no side can cover the hole without stacking windows: the windows are then left where they are.
    public static func frames(filling hole: CGRect, frames: [CGRect], gap: Double, reserved: [CGRect] = []) -> [CGRect]? {
        Self.frames(filling: hole, frames: frames, gap: gap, reserved: reserved, acrossSpace: false)
            ?? Self.frames(filling: hole, frames: frames, gap: gap, reserved: reserved, acrossSpace: true)
    }

    private static func frames(filling hole: CGRect, frames: [CGRect], gap: Double, reserved: [CGRect],
                               acrossSpace: Bool) -> [CGRect]? {
        let reach = gap + SplitReflow.slack
        var best: (rank: Int, frames: [CGRect])?
        for side in SplitReflow.Side.allCases {
            let facing = side.opposite  // the neighbours' edge that faces the hole
            let span = side.across(hole)
            let spaces = frames.indices.compactMap { j -> (Int, Double)? in
                let edge = facing.value(frames[j])
                let space = side.isHigh ? edge - side.value(hole) : side.value(hole) - edge
                guard space >= -SplitLearner.overlapTolerance,
                      span.overlap(side.across(frames[j])) > SplitLearner.overlapTolerance else { return nil }
                return (j, space)
            }
            let nearest = acrossSpace ? max(spaces.map(\.1).min() ?? 0, 0) : 0
            let beside = spaces.filter { $0.1 <= nearest + reach }.map(\.0)
            guard let rank = beside.min(), rank < best?.rank ?? .max else { continue }
            let extents = beside.map { side.across(frames[$0]) }.sorted { $0.lo < $1.lo }
            guard let first = extents.first, let last = extents.last,
                  abs(first.lo - span.lo) <= reach, abs(last.hi - span.hi) <= reach,
                  zip(extents, extents.dropFirst()).allSatisfy({ $1.lo - $0.hi <= reach }) else { continue }
            var result = frames
            for j in beside { _ = facing.set(&result[j], to: facing.value(hole)) }
            guard !SplitReflow.stacked(result), GroupTiling.keepsClear(result, of: reserved) else { continue }
            best = (rank, result)
        }
        return best?.frames
    }

    /// `frames` once every hole in `holes` that some side can cover is filled. A hole nothing faces yet is tried again
    /// after another fills, so adjacent closed windows (an app quitting with two columns) are covered in any order.
    /// A local fill can also cover a second hole as it grows across empty space. With `requireAll`, any remaining
    /// exposed hole rejects the partial result so its caller can rebuild the group.
    /// Reserved slots block growth and cannot grow themselves.
    public static func frames(filling holes: [CGRect], frames: [CGRect], gap: Double, requireAll: Bool = false,
                              reserved: [CGRect] = []) -> [CGRect]? {
        var result = frames
        var open = holes
        while !open.isEmpty {
            let before = open.count
            open.removeAll { hole in
                guard let next = Self.frames(filling: hole, frames: result, gap: gap, reserved: reserved) else { return false }
                result = next
                return true
            }
            if open.count == before { break }  // no progress: what is left can't be covered
        }
        if requireAll && !covers(holes, with: result, gap: gap) { return nil }
        return open.count < holes.count ? result : nil
    }

    /// Check the actual union, crediting the configured seam between neighbours
    /// sharing a vacancy. A pre-existing inset outside these holes can stay open.
    public static func covers(_ holes: [CGRect], with frames: [CGRect], gap: Double) -> Bool {
        let tiles = frames.map { $0.insetBy(dx: -gap / 2, dy: -gap / 2) }
        return !holes.contains { WindowVisibility.exposedIndices(tiles + [$0]).contains(tiles.count) }
    }
}
