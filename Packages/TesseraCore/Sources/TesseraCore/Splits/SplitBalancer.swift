import CoreGraphics

/// Unified layout balancer shared across Ring/shortcut snaps, window closes, and open-corner joins.
/// Coordinates are AppKit orientation (`y` measured upward from bottom), as everywhere in `Splits`.
public enum SplitBalancer {
    /// Learned splits covering at least this fraction of `usable` (crediting display gaps) count as full coverage.
    public static let fullCoverageThreshold: Double = 0.95

    /// True when `goal` is a focus/overview move (`Maximize` or floating `Center`) that should not rebalance neighbours.
    public static func isFocusMove(_ goal: CGRect, usable: CGRect, gap: Double) -> Bool {
        let slack = max(0, gap) + SplitReflow.slack
        let fullWidth = abs(goal.minX - usable.minX) <= slack && abs(goal.maxX - usable.maxX) <= slack
        let fullHeight = abs(goal.minY - usable.minY) <= slack && abs(goal.maxY - usable.maxY) <= slack
        if fullWidth && fullHeight { return true }
        let touchesAnyEdge = abs(goal.minX - usable.minX) <= slack || abs(goal.maxX - usable.maxX) <= slack
            || abs(goal.minY - usable.minY) <= slack || abs(goal.maxY - usable.maxY) <= slack
        return !touchesAnyEdge
    }

    /// Computes balanced frames for `currentFrames` after placing `targetIndex` at exact `goal`.
    /// Returns `nil` when rebalancing does not apply (`Maximize`, `Center`, lone window, or minimum-size overflow).
    public static func rebalanceAfterSnap(
        targetIndex: Int, goal: CGRect, currentFrames: [CGRect], usable: CGRect, gap: Double, portrait: Bool,
        minimumTileSize: CGSize, maxColumns: Int, maxRows: Int, allowsOverflowStacking: Bool,
        mruOrder: [Int]? = nil, assumeLoose: Bool = false
    ) -> [CGRect]? {
        guard currentFrames.indices.contains(targetIndex), currentFrames.count > 1,
              usable.width > 0, usable.height > 0, gap.isFinite, gap >= 0 else { return nil }
        let clippedGoal = goal.intersection(usable)
        guard !clippedGoal.isNull, clippedGoal.width > 0, clippedGoal.height > 0 else { return nil }
        guard !isFocusMove(clippedGoal, usable: usable, gap: gap) else { return nil }

        let axis: BalancerAxis = portrait ? .vertical : .horizontal
        let slack = gap + SplitReflow.slack
        let pBounds = axis.primary(usable)
        let cBounds = axis.cross(usable)
        let goalP = axis.primary(clippedGoal)
        let goalC = axis.cross(clippedGoal)

        let fullPrimary = abs(goalP.lo - pBounds.lo) <= slack && abs(goalP.hi - pBounds.hi) <= slack
        let fullCross = abs(goalC.lo - cBounds.lo) <= slack && abs(goalC.hi - cBounds.hi) <= slack
        guard !(fullPrimary && fullCross) else { return nil }

        let others = currentFrames.indices.filter { $0 != targetIndex }.map { (index: $0, frame: currentFrames[$0]) }
        let mruRank = Dictionary(uniqueKeysWithValues: (mruOrder ?? Array(currentFrames.indices)).enumerated().map { ($1, $0) })

        let placed: [Int: CGRect]?
        if fullPrimary && !fullCross {
            // Rule 4: Full-primary, partial-cross snap (e.g., Top Half / Bottom Half on landscape).
            placed = rebalanceFullPrimaryBand(goalC: goalC, pBounds: pBounds, cBounds: cBounds, others: others,
                                              gap: gap, minimumTileSize: minimumTileSize,
                                              maxColumns: maxColumns, maxRows: maxRows, axis: axis)
        } else if fullCross && !fullPrimary {
            // Rule 2: Full-cross-span snap (e.g., Left Half, Right Half, Columns 1–2, interior column).
            let otherTracks = parseTracks(others, axis: axis, flatIfOverlapping: assumeLoose)
            placed = packIntoFreeStrips(tracks: otherTracks, around: goalP, pBounds: pBounds, cBounds: cBounds,
                                        gap: gap, minimumTileSize: minimumTileSize,
                                        maxColumns: maxColumns, maxRows: maxRows,
                                        allowsOverflowStacking: allowsOverflowStacking, axis: axis)
        } else {
            // Rule 3: Corner / partial-primary + partial-cross snap.
            placed = rebalanceCornerSnap(goal: clippedGoal, goalP: goalP, goalC: goalC, pBounds: pBounds, cBounds: cBounds,
                                         others: others, mruRank: mruRank, gap: gap,
                                         minimumTileSize: minimumTileSize, maxColumns: maxColumns, maxRows: maxRows,
                                         allowsOverflowStacking: allowsOverflowStacking, assumeLoose: assumeLoose, axis: axis)
        }

        guard let placed else { return nil }
        var result = currentFrames
        result[targetIndex] = goal
        for (index, frame) in placed { result[index] = frame }
        guard !SplitReflow.stacked(result) else { return nil }
        return result
    }

    // MARK: - Snap Rules

    private static func rebalanceFullPrimaryBand(
        goalC: Interval, pBounds: Interval, cBounds: Interval, others: [(index: Int, frame: CGRect)],
        gap: Double, minimumTileSize: CGSize, maxColumns: Int, maxRows: Int, axis: BalancerAxis
    ) -> [Int: CGRect]? {
        let slack = gap + SplitReflow.slack
        guard axis.maxCrossCells(maxColumns: maxColumns, maxRows: maxRows) >= 2,
              pBounds.length >= axis.minPrimary(minimumTileSize) - 0.5,
              let partnerCross = complementaryBand(for: goalC, within: cBounds, gap: gap, slack: slack),
              partnerCross.length >= axis.minCross(minimumTileSize) - 0.5 else { return nil }
        if others.count == 1 {
            return [others[0].index: axis.rect(primary: pBounds, cross: partnerCross)]
        }
        let flat = others.sorted { axis.primary($0.frame).lo < axis.primary($1.frame).lo }.map { item in
            let p = axis.primary(item.frame)
            return BalancerTrack(span: p, cells: [BalancerCell(index: item.index, crossSpan: partnerCross, weight: 1)])
        }
        return packTracks(flat, into: pBounds, crossBounds: partnerCross, gap: gap,
                          minPrimary: axis.minPrimary(minimumTileSize), minCross: axis.minCross(minimumTileSize),
                          maxPrimaryTracks: axis.maxPrimaryTracks(maxColumns: maxColumns, maxRows: maxRows),
                          maxCrossCells: 1, allowsOverflowStacking: false, axis: axis)
    }

    private static func rebalanceCornerSnap(
        goal: CGRect, goalP: Interval, goalC: Interval, pBounds: Interval, cBounds: Interval,
        others: [(index: Int, frame: CGRect)], mruRank: [Int: Int], gap: Double,
        minimumTileSize: CGSize, maxColumns: Int, maxRows: Int,
        allowsOverflowStacking: Bool, assumeLoose: Bool, axis: BalancerAxis
    ) -> [Int: CGRect]? {
        let slack = gap + SplitReflow.slack
        let minCross = axis.minCross(minimumTileSize)
        let maxCross = axis.maxCrossCells(maxColumns: maxColumns, maxRows: maxRows)
        guard let partnerC = complementaryBand(for: goalC, within: cBounds, gap: gap, slack: slack),
              partnerC.length >= minCross - 0.5 else { return nil }
        let partnerSlot = axis.rect(primary: goalP, cross: partnerC)

        // Case 3c: Only 1 other window — fill the larger primary strip full-height, leaving partnerSlot open.
        if others.count == 1 {
            let strips = freePrimaryStrips(around: goalP, within: pBounds, gap: gap, slack: slack)
            guard axis.maxPrimaryTracks(maxColumns: maxColumns, maxRows: maxRows) >= 2,
                  let best = strips.max(by: { $0.length < $1.length }),
                  best.length >= axis.minPrimary(minimumTileSize) - 0.5 else { return nil }
            return [others[0].index: axis.rect(primary: best, cross: cBounds)]
        }

        guard goalP.length >= axis.minPrimary(minimumTileSize) - 0.5 else { return nil }
        // Case 3a: Check for existing complementary partner already occupying `partnerSlot` without overlapping `goal`.
        let existingPartners = others.filter { item in
            let p = axis.primary(item.frame)
            let c = axis.cross(item.frame)
            let intersection = item.frame.intersection(goal)
            let overlapsGoal = !intersection.isNull
                && intersection.width > SplitLearner.overlapTolerance
                && intersection.height > SplitLearner.overlapTolerance
            return !overlapsGoal && p.sharesBand(with: goalP) && c.sharesBand(with: partnerC)
        }
        if !existingPartners.isEmpty {
            let partnerIndices = Set(existingPartners.map(\.index))
            var placed: [Int: CGRect] = [:]
            let orderedPartners = existingPartners.sorted { axis.cross($0.frame).lo < axis.cross($1.frame).lo }
            let crossBudget = partnerC.length - gap * Double(orderedPartners.count - 1)
            guard orderedPartners.count + 1 <= maxCross,
                  crossBudget >= minCross * Double(orderedPartners.count) - 0.5 else { return nil }
            let heights = allocateProportionally(weights: orderedPartners.map { max(axis.cross($0.frame).length, 1) },
                                                 budget: crossBudget,
                                                 minimum: min(minCross, crossBudget / Double(orderedPartners.count)))
            var yCursor = partnerC.lo
            for (i, item) in orderedPartners.enumerated() {
                placed[item.index] = axis.rect(primary: goalP, cross: Interval(lo: yCursor, hi: yCursor + heights[i]))
                yCursor += heights[i] + gap
            }
            let remaining = others.filter { !partnerIndices.contains($0.index) }
            guard let rest = packRemainingTracks(remaining, around: goalP, pBounds: pBounds, cBounds: cBounds,
                                                 gap: gap, minimumTileSize: minimumTileSize,
                                                 maxColumns: maxColumns, maxRows: maxRows,
                                                 allowsOverflowStacking: allowsOverflowStacking,
                                                 assumeLoose: assumeLoose, axis: axis) else { return nil }
            for (k, v) in rest { placed[k] = v }
            return placed
        }

        // Case 3b: Pick one partner window from `others` to pair into `partnerSlot`.
        guard maxCross >= 2 else { return nil }
        guard let partnerIndex = pickCornerPartner(others: others, goal: goal, partnerSlot: partnerSlot,
                                                   goalP: goalP, pBounds: pBounds, gap: gap, slack: slack,
                                                   mruRank: mruRank, assumeLoose: assumeLoose, axis: axis) else { return nil }
        var placed: [Int: CGRect] = [partnerIndex: partnerSlot]
        let remaining = others.filter { $0.index != partnerIndex }
        guard let rest = packRemainingTracks(remaining, around: goalP, pBounds: pBounds, cBounds: cBounds,
                                             gap: gap, minimumTileSize: minimumTileSize,
                                             maxColumns: maxColumns, maxRows: maxRows,
                                             allowsOverflowStacking: allowsOverflowStacking,
                                             assumeLoose: assumeLoose, axis: axis) else { return nil }
        for (k, v) in rest { placed[k] = v }
        return placed
    }

    private static func pickCornerPartner(
        others: [(index: Int, frame: CGRect)], goal: CGRect, partnerSlot: CGRect,
        goalP: Interval, pBounds: Interval, gap: Double, slack: Double,
        mruRank: [Int: Int], assumeLoose: Bool, axis: BalancerAxis
    ) -> Int? {
        let strips = freePrimaryStrips(around: goalP, within: pBounds, gap: gap, slack: slack)
        let goalMid = (goalP.lo + goalP.hi) / 2
        let tracks = parseTracks(others, axis: axis, flatIfOverlapping: assumeLoose)

        // When `goal` is in the interior (2 free strips) and both sides have tracks, avoid emptying a 1-track side
        // so windows don't unnecessarily jump across `goal`.
        if strips.count == 2 {
            let leftTracks = tracks.filter { $0.mid < goalMid }
            let rightTracks = tracks.filter { $0.mid >= goalMid }
            if leftTracks.count == 1 && rightTracks.count >= 2 {
                return nearestCell(in: rightTracks, to: goalP, mruRank: mruRank)
            }
            if rightTracks.count == 1 && leftTracks.count >= 2 {
                return nearestCell(in: leftTracks, to: goalP, mruRank: mruRank)
            }
        }

        // 1. Highest overlap area with `goal` or `partnerSlot` (tie-break by MRU).
        let overlapping = others.compactMap { item -> (index: Int, area: Double)? in
            let area = overlapArea(item.frame, goal) + overlapArea(item.frame, partnerSlot)
            return area > 1 ? (item.index, area) : nil
        }
        if let best = overlapping.max(by: { a, b in
            if abs(a.area - b.area) > 1 { return a.area < b.area }
            return (mruRank[a.index] ?? .max) > (mruRank[b.index] ?? .max)
        }) {
            return best.index
        }

        // 2. Nearest single-cell track beside `goal`, else nearest cell in closest stacked track.
        let singleTracks = tracks.filter { $0.cells.count == 1 }
        return nearestCell(in: singleTracks.isEmpty ? tracks : singleTracks, to: goalP, mruRank: mruRank)
    }

    private static func nearestCell(in tracks: [BalancerTrack], to goalP: Interval, mruRank: [Int: Int]) -> Int? {
        let bestTrack = tracks.min { a, b in
            let da = min(abs(a.span.hi - goalP.lo), abs(a.span.lo - goalP.hi))
            let db = min(abs(b.span.hi - goalP.lo), abs(b.span.lo - goalP.hi))
            if abs(da - db) > 1 { return da < db }
            let ra = a.cells.map { mruRank[$0.index] ?? .max }.min() ?? .max
            let rb = b.cells.map { mruRank[$0.index] ?? .max }.min() ?? .max
            return ra < rb
        }
        return bestTrack?.cells.min { (mruRank[$0.index] ?? .max) < (mruRank[$1.index] ?? .max) }?.index
    }

    private static func packRemainingTracks(
        _ remaining: [(index: Int, frame: CGRect)], around goalP: Interval, pBounds: Interval, cBounds: Interval,
        gap: Double, minimumTileSize: CGSize, maxColumns: Int, maxRows: Int,
        allowsOverflowStacking: Bool, assumeLoose: Bool, axis: BalancerAxis
    ) -> [Int: CGRect]? {
        guard !remaining.isEmpty else { return [:] }
        let tracks = parseTracks(remaining, axis: axis, flatIfOverlapping: assumeLoose)
        return packIntoFreeStrips(tracks: tracks, around: goalP, pBounds: pBounds, cBounds: cBounds,
                                  gap: gap, minimumTileSize: minimumTileSize,
                                  maxColumns: maxColumns, maxRows: maxRows,
                                  allowsOverflowStacking: allowsOverflowStacking, axis: axis)
    }

    private static func packIntoFreeStrips(
        tracks: [BalancerTrack], around goalP: Interval, pBounds: Interval, cBounds: Interval,
        gap: Double, minimumTileSize: CGSize, maxColumns: Int, maxRows: Int,
        allowsOverflowStacking: Bool, axis: BalancerAxis
    ) -> [Int: CGRect]? {
        guard !tracks.isEmpty else { return [:] }
        let slack = gap + SplitReflow.slack
        let strips = freePrimaryStrips(around: goalP, within: pBounds, gap: gap, slack: slack)
        guard !strips.isEmpty else { return nil }
        let minP = axis.minPrimary(minimumTileSize)
        let minC = axis.minCross(minimumTileSize)
        let maxP = axis.maxPrimaryTracks(maxColumns: maxColumns, maxRows: maxRows) - 1
        guard maxP > 0 else { return nil }
        let maxC = axis.maxCrossCells(maxColumns: maxColumns, maxRows: maxRows)

        if strips.count == 1 {
            return packTracks(tracks, into: strips[0], crossBounds: cBounds, gap: gap,
                              minPrimary: minP, minCross: minC, maxPrimaryTracks: maxP, maxCrossCells: maxC,
                              allowsOverflowStacking: allowsOverflowStacking, axis: axis)
        }

        let goalMid = (goalP.lo + goalP.hi) / 2
        let leftFits = strips[0].length >= minP - 0.5
        let rightFits = strips[1].length >= minP - 0.5
        var left = tracks.filter { $0.mid < goalMid }
        var right = tracks.filter { $0.mid >= goalMid }
        if !leftFits && rightFits { right = left + right; left = [] }
        else if !rightFits && leftFits { left = left + right; right = [] }
        else if left.isEmpty && right.count >= 2 && leftFits { left.append(right.removeFirst()) }
        else if right.isEmpty && left.count >= 2 && rightFits { right.insert(left.removeLast(), at: 0) }
        else if left.isEmpty && right.count == 1 && leftFits && strips[0].length > strips[1].length { left.append(right.removeFirst()) }
        else if right.isEmpty && left.count == 1 && rightFits && strips[1].length > strips[0].length { right.append(left.removeFirst()) }

        var combined: [Int: CGRect] = [:]
        var leftUsed = 0
        if !left.isEmpty {
            let leftBudget = max(1, maxP - (right.isEmpty ? 0 : 1))
            guard let pLeft = packTracks(left, into: strips[0], crossBounds: cBounds, gap: gap,
                                         minPrimary: minP, minCross: minC,
                                         maxPrimaryTracks: leftBudget,
                                         maxCrossCells: maxC, allowsOverflowStacking: allowsOverflowStacking, axis: axis) else { return nil }
            leftUsed = distinctPrimaryTrackCount(pLeft.values, axis: axis)
            for (k, v) in pLeft { combined[k] = v }
        }
        if !right.isEmpty {
            let rightBudget = maxP - leftUsed
            guard rightBudget >= 1 else { return nil }
            guard let pRight = packTracks(right, into: strips[1], crossBounds: cBounds, gap: gap,
                                          minPrimary: minP, minCross: minC,
                                          maxPrimaryTracks: rightBudget,
                                          maxCrossCells: maxC, allowsOverflowStacking: allowsOverflowStacking, axis: axis) else { return nil }
            let rightUsed = distinctPrimaryTrackCount(pRight.values, axis: axis)
            guard leftUsed + rightUsed <= maxP else { return nil }
            for (k, v) in pRight { combined[k] = v }
        }
        return combined
    }

    private static func distinctPrimaryTrackCount(_ frames: some Collection<CGRect>, axis: BalancerAxis) -> Int {
        var spans: [Interval] = []
        for frame in frames {
            let p = axis.primary(frame)
            if !spans.contains(where: { abs($0.lo - p.lo) <= 1 && abs($0.hi - p.hi) <= 1 }) {
                spans.append(p)
            }
        }
        return spans.count
    }
}
