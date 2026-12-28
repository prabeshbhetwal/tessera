import CoreGraphics

extension LearnedSplit {
    /// This split as it looks on `usable` with the display's gap at `gap` now. Each divider stays where it is and the
    /// space at it becomes exactly `gap`. Outer edges stay put, and so does a wider space that was left on purpose. A
    /// split that doesn't know the gap and size it was made with, or one with a slot too small for the new gap, comes
    /// back unchanged.
    public func following(gap: Double, usable: CGRect) -> LearnedSplit {
        guard let made = self.gap, let width = usableWidth, let height = usableHeight,
              [made, width, height, gap].allSatisfy(\.isFinite), made >= 0, width > 0, height > 0, gap >= 0,
              usable.width > 0, usable.height > 0 else { return self }
        guard abs(gap - made) > 0.01 || abs(usable.width - width) > 0.5 || abs(usable.height - height) > 0.5 else { return self }
        let old = slots.map { $0.rect.absolute(in: usable) }
        var new = old
        for i in old.indices {
            for side in SplitReflow.Side.allCases {
                let edge = side.value(old[i])
                // The space kept as a fraction, so it grew or shrank with the display.
                let scaled = made * (side.isX ? usable.width / width : usable.height / height)
                let spaces = old.indices.compactMap { j -> Double? in
                    let space = (side.opposite.value(old[j]) - edge) * (side.isHigh ? 1 : -1)
                    return i != j && abs(space - scaled) <= Self.seamTolerance
                        && side.across(old[i]).sharesBand(with: side.across(old[j])) ? space : nil
                }
                guard let space = spaces.min(by: { abs($0 - scaled) < abs($1 - scaled) }) else { continue }
                let inward = (gap - space) / 2 * (side.isHigh ? -1 : 1)
                guard side.set(&new[i], to: edge + inward) > 0 else { return self }
            }
        }
        var split = self
        for i in new.indices { split.slots[i].rect = UnitRect(new[i], in: usable) }
        split.gap = gap
        split.usableWidth = usable.width
        split.usableHeight = usable.height
        return split
    }

    /// The learner sets every ordinary divider to exactly the gap; this only allows for rounding in a settings file.
    private static let seamTolerance: Double = 1
}
