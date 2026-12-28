import CoreGraphics

extension LearnedSplit {
    /// This split as it looks with the display's gap at `gap` now. Each divider stays where it is and only the space at
    /// it changes. Outer edges stay put, and so does a wider space that was left on purpose. A split with no recorded
    /// gap, or one with a slot too small for the new gap, comes back unchanged.
    public func following(gap: Double, usable: CGRect) -> LearnedSplit {
        guard let made = self.gap, made.isFinite, made >= 0, gap.isFinite, gap >= 0, abs(gap - made) > 0.01,
              usable.width > 0, usable.height > 0 else { return self }
        let old = slots.map { $0.rect.absolute(in: usable) }
        var new = old
        for i in old.indices {
            for side in SplitReflow.Side.allCases {
                let edge = side.value(old[i])
                let facesNeighbour = old.indices.contains { j in
                    let space = (side.opposite.value(old[j]) - edge) * (side.isHigh ? 1 : -1)
                    return i != j && abs(space - made) <= Self.seamTolerance
                        && side.across(old[i]).sharesBand(with: side.across(old[j]))
                }
                guard facesNeighbour else { continue }
                let inward = (gap - made) / 2 * (side.isHigh ? -1 : 1)
                guard side.set(&new[i], to: edge + inward) > 0 else { return self }
            }
        }
        var split = self
        for i in new.indices { split.slots[i].rect = UnitRect(new[i], in: usable) }
        split.gap = gap
        return split
    }

    /// The learner sets every ordinary divider to exactly the gap; this allows for a display that has since been resized.
    private static let seamTolerance: Double = 4
}
