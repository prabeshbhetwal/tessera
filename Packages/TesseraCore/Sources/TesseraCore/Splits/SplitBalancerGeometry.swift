import CoreGraphics

/// Layout axis for `SplitBalancer`: column-primary (`horizontal`) or row-primary (`vertical`).
enum BalancerAxis {
    case horizontal
    case vertical

    var isVertical: Bool { self == .vertical }

    /// Primary span: left-to-right for columns, top-to-bottom (negated AppKit Y) for rows.
    func primary(_ rect: CGRect) -> Interval {
        switch self {
        case .horizontal: Interval(lo: rect.minX, hi: rect.maxX)
        case .vertical: Interval(lo: -rect.maxY, hi: -rect.minY)
        }
    }

    /// Cross span: top-to-bottom (negated AppKit Y) inside columns, left-to-right inside rows.
    func cross(_ rect: CGRect) -> Interval {
        switch self {
        case .horizontal: Interval(lo: -rect.maxY, hi: -rect.minY)
        case .vertical: Interval(lo: rect.minX, hi: rect.maxX)
        }
    }

    func rect(primary: Interval, cross: Interval) -> CGRect {
        switch self {
        case .horizontal:
            CGRect(x: primary.lo, y: -cross.hi, width: primary.length, height: cross.length)
        case .vertical:
            CGRect(x: cross.lo, y: -primary.hi, width: cross.length, height: primary.length)
        }
    }

    func minPrimary(_ size: CGSize) -> Double {
        max(SplitReflow.minimumSide, Double(isVertical ? size.height : size.width))
    }

    func minCross(_ size: CGSize) -> Double {
        max(SplitReflow.minimumSide, Double(isVertical ? size.width : size.height))
    }

    func maxPrimaryTracks(maxColumns: Int, maxRows: Int) -> Int {
        max(1, isVertical ? maxRows : maxColumns)
    }

    func maxCrossCells(maxColumns: Int, maxRows: Int) -> Int {
        max(1, isVertical ? maxColumns : maxRows)
    }
}

struct BalancerCell {
    let index: Int
    var crossSpan: Interval
    var weight: Double
}

struct BalancerTrack {
    var span: Interval
    var cells: [BalancerCell]

    var mid: Double { (span.lo + span.hi) / 2 }
}

extension SplitBalancer {
    /// Picks column-primary on landscape (row-primary on portrait), switching to the perpendicular orientation
    /// only when an existing non-overlapping layout clearly has a full-width top/bottom band (e.g. Top Half
    /// over side-by-side bottom windows).
    static func detectOrientation(frames: [CGRect], usable: CGRect, gap: Double, portrait: Bool) -> BalancerAxis {
        let primary: BalancerAxis = portrait ? .vertical : .horizontal
        let perpendicular: BalancerAxis = portrait ? .horizontal : .vertical
        guard frames.count >= 2, !SplitReflow.stacked(frames) else { return primary }
        let slack = gap + SplitReflow.slack
        let pBounds = primary.primary(usable)
        let cBounds = primary.cross(usable)
        // A full-primary, partial-cross window alongside non-band-sharing windows indicates a row-primary split.
        let hasFullPrimaryBand = frames.contains { frame in
            let p = primary.primary(frame)
            let c = primary.cross(frame)
            return abs(p.lo - pBounds.lo) <= slack && abs(p.hi - pBounds.hi) <= slack
                && c.length < cBounds.length - slack
        }
        if hasFullPrimaryBand {
            let distinctRows = frames.indices.contains { i in
                frames.indices.dropFirst(i + 1).contains { j in
                    !primary.cross(frames[i]).sharesBand(with: primary.cross(frames[j]))
                }
            }
            if distinctRows { return perpendicular }
        }
        return primary
    }

    /// Groups `indexed` frames into ordered tracks along `axis`. Overlapping floating windows become flat
    /// single-cell tracks ordered by primary centre when `flatIfOverlapping` is true.
    static func parseTracks(_ indexed: [(index: Int, frame: CGRect)], axis: BalancerAxis,
                            flatIfOverlapping: Bool = false) -> [BalancerTrack] {
        guard !indexed.isEmpty else { return [] }
        if flatIfOverlapping && SplitReflow.stacked(indexed.map(\.frame)) {
            return indexed.sorted { a, b in
                let (pa, pb) = (axis.primary(a.frame), axis.primary(b.frame))
                let (ma, mb) = ((pa.lo + pa.hi) / 2, (pb.lo + pb.hi) / 2)
                if abs(ma - mb) > 1 { return ma < mb }
                let (ca, cb) = (axis.cross(a.frame), axis.cross(b.frame))
                if abs(ca.lo - cb.lo) > 1 { return ca.lo < cb.lo }
                return a.index < b.index
            }.map { item in
                let p = axis.primary(item.frame)
                let c = axis.cross(item.frame)
                return BalancerTrack(span: p, cells: [BalancerCell(index: item.index, crossSpan: c, weight: max(c.length, 1))])
            }
        }

        let sorted = indexed.sorted { a, b in
            let (pa, pb) = (axis.primary(a.frame), axis.primary(b.frame))
            if abs(pa.lo - pb.lo) > 1 { return pa.lo < pb.lo }
            let (ca, cb) = (axis.cross(a.frame), axis.cross(b.frame))
            if abs(ca.lo - cb.lo) > 1 { return ca.lo < cb.lo }
            return a.index < b.index
        }
        var tracks: [BalancerTrack] = []
        for item in sorted {
            let p = axis.primary(item.frame)
            let c = axis.cross(item.frame)
            if let existing = tracks.firstIndex(where: { track in
                track.span.sharesBand(with: p)
                    && track.cells.allSatisfy { !$0.crossSpan.sharesBand(with: c) }
            }) {
                tracks[existing].span = Interval(lo: min(tracks[existing].span.lo, p.lo),
                                                 hi: max(tracks[existing].span.hi, p.hi))
                tracks[existing].cells.append(BalancerCell(index: item.index, crossSpan: c, weight: max(c.length, 1)))
            } else {
                tracks.append(BalancerTrack(span: p, cells: [BalancerCell(index: item.index, crossSpan: c, weight: max(c.length, 1))]))
            }
        }
        for i in tracks.indices {
            tracks[i].cells.sort { a, b in
                if abs(a.crossSpan.lo - b.crossSpan.lo) > 1 { return a.crossSpan.lo < b.crossSpan.lo }
                return a.index < b.index
            }
        }
        tracks.sort { a, b in
            if abs(a.span.lo - b.span.lo) > 1 { return a.span.lo < b.span.lo }
            return (a.cells.first?.index ?? 0) < (b.cells.first?.index ?? 0)
        }
        return tracks
    }

    /// Packs `tracks` across `strip` (primary axis) and `crossBounds` (cross axis) with zero empty space.
    /// Merges adjacent single-cell tracks into vertical stacks when overflowing if `allowsOverflowStacking` is true.
    static func packTracks(_ initial: [BalancerTrack], into strip: Interval, crossBounds: Interval,
                           gap: Double, minPrimary: Double, minCross: Double,
                           maxPrimaryTracks: Int, maxCrossCells: Int,
                           allowsOverflowStacking: Bool, axis: BalancerAxis) -> [Int: CGRect]? {
        guard !initial.isEmpty else { return [:] }
        guard strip.length > 0, crossBounds.length > 0 else { return nil }
        var tracks = initial

        func fitsPrimary(_ list: [BalancerTrack]) -> Bool {
            guard list.count <= maxPrimaryTracks else { return false }
            let budget = strip.length - gap * Double(list.count - 1)
            return budget >= minPrimary * Double(list.count) - 0.5
        }

        while !fitsPrimary(tracks) {
            guard allowsOverflowStacking, maxCrossCells > 1, tracks.count > 1 else { return nil }
            // Merge the rightmost adjacent pair whose combined cell count fits `maxCrossCells` and `minCross`.
            guard let pairIndex = (0..<(tracks.count - 1)).reversed().first(where: { i in
                let combined = tracks[i].cells.count + tracks[i + 1].cells.count
                guard combined <= maxCrossCells else { return false }
                let crossBudget = crossBounds.length - gap * Double(combined - 1)
                return crossBudget >= minCross * Double(combined) - 0.5
            }) else { return nil }
            let mergedCells = (tracks[pairIndex].cells + tracks[pairIndex + 1].cells).map {
                BalancerCell(index: $0.index, crossSpan: $0.crossSpan, weight: 1)
            }
            let mergedSpan = Interval(lo: min(tracks[pairIndex].span.lo, tracks[pairIndex + 1].span.lo),
                                      hi: max(tracks[pairIndex].span.hi, tracks[pairIndex + 1].span.hi))
            tracks[pairIndex] = BalancerTrack(span: mergedSpan, cells: mergedCells)
            tracks.remove(at: pairIndex + 1)
        }

        // Verify every track's cross stack satisfies `minCross`.
        for track in tracks {
            let count = track.cells.count
            let crossBudget = crossBounds.length - gap * Double(count - 1)
            guard count <= maxCrossCells, crossBudget >= minCross * Double(count) - 0.5 else { return nil }
        }

        let primaryBudget = strip.length - gap * Double(tracks.count - 1)
        let widths = allocateProportionally(weights: tracks.map { max($0.span.length, 1) },
                                            budget: primaryBudget, minimum: min(minPrimary, primaryBudget / Double(tracks.count)))

        var placed: [Int: CGRect] = [:]
        var cursor = strip.lo
        for (trackIndex, track) in tracks.enumerated() {
            let trackWidth = widths[trackIndex]
            let pSpan = Interval(lo: cursor, hi: cursor + trackWidth)
            let crossBudget = crossBounds.length - gap * Double(track.cells.count - 1)
            let heights = allocateProportionally(weights: track.cells.map { max($0.weight, 1) },
                                                 budget: crossBudget,
                                                 minimum: min(minCross, crossBudget / Double(track.cells.count)))
            var crossCursor = crossBounds.lo
            for (cellIndex, cell) in track.cells.enumerated() {
                let h = heights[cellIndex]
                placed[cell.index] = axis.rect(primary: pSpan, cross: Interval(lo: crossCursor, hi: crossCursor + h))
                crossCursor += h + gap
            }
            cursor += trackWidth + gap
        }
        return placed
    }

    /// Water-filling proportional allocator guaranteeing every item receives at least `minimum` and sums to `budget`.
    static func allocateProportionally(weights: [Double], budget: Double, minimum: Double) -> [Double] {
        guard !weights.isEmpty else { return [] }
        let floor = max(0, min(minimum, budget / Double(weights.count)))
        var sizes = [Double](repeating: 0, count: weights.count)
        var isFree = [Bool](repeating: true, count: weights.count)
        var freeCount = weights.count
        var remaining = budget

        while freeCount > 0 {
            let passRemaining = remaining
            let passFreeCount = freeCount
            var totalWeight = 0.0
            for i in weights.indices where isFree[i] {
                totalWeight += max(weights[i], 1)
            }
            var clampedAny = false
            for i in weights.indices where isFree[i] {
                let share = totalWeight > 0
                    ? passRemaining * (max(weights[i], 1) / totalWeight)
                    : passRemaining / Double(passFreeCount)
                if share < floor - 0.001 {
                    sizes[i] = floor
                    remaining -= floor
                    isFree[i] = false
                    freeCount -= 1
                    clampedAny = true
                }
            }
            if !clampedAny {
                for i in weights.indices where isFree[i] {
                    sizes[i] = totalWeight > 0
                        ? passRemaining * (max(weights[i], 1) / totalWeight)
                        : passRemaining / Double(passFreeCount)
                }
                break
            }
        }
        return sizes
    }

    static func freePrimaryStrips(around goalP: Interval, within bounds: Interval, gap: Double, slack: Double) -> [Interval] {
        var result: [Interval] = []
        if goalP.lo - bounds.lo > slack {
            let strip = Interval(lo: bounds.lo, hi: goalP.lo - gap)
            if strip.length > 0 { result.append(strip) }
        }
        if bounds.hi - goalP.hi > slack {
            let strip = Interval(lo: goalP.hi + gap, hi: bounds.hi)
            if strip.length > 0 { result.append(strip) }
        }
        return result
    }

    static func complementaryBand(for span: Interval, within bounds: Interval, gap: Double, slack: Double) -> Interval? {
        let touchesLo = abs(span.lo - bounds.lo) <= slack
        let touchesHi = abs(span.hi - bounds.hi) <= slack
        if touchesLo && !touchesHi {
            let rest = Interval(lo: span.hi + gap, hi: bounds.hi)
            return rest.length > 0 ? rest : nil
        }
        if touchesHi && !touchesLo {
            let rest = Interval(lo: bounds.lo, hi: span.lo - gap)
            return rest.length > 0 ? rest : nil
        }
        let above = Interval(lo: bounds.lo, hi: span.lo - gap)
        let below = Interval(lo: span.hi + gap, hi: bounds.hi)
        let best = above.length >= below.length ? above : below
        return best.length > 0 ? best : nil
    }

    static func overlapArea(_ a: CGRect, _ b: CGRect) -> Double {
        let inter = a.intersection(b)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return 0 }
        return Double(inter.width * inter.height)
    }
}
