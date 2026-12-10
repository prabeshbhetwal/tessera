import CoreGraphics

/// Result of rebalancing surviving windows after one or more windows close.
public struct CloseRebalancePlan: Equatable, Sendable {
    public let frames: [CGRect]
    /// True when every closed window shared a multi-cell stacked track with at least one survivor.
    public let inTrackCornerClose: Bool

    public init(frames: [CGRect], inTrackCornerClose: Bool) {
        self.frames = frames
        self.inTrackCornerClose = inTrackCornerClose
    }
}

extension SplitBalancer {
    /// True when `split` covers at least `fullCoverageThreshold` of `usable` once display gaps are credited.
    public static func hasFullCoverage(_ split: LearnedSplit, usable: CGRect, gap: Double) -> Bool {
        split.coverage(in: usable, gap: gap) >= fullCoverageThreshold
    }

    /// Detects a clean 2-window open-corner layout (`[A (full) | B (half) / empty]`) and returns the exact
    /// open corner slot so a newly opened 3rd window can slot right in without reshuffling `A` and `B`.
    public static func openCornerSlot(in frames: [CGRect], usable: CGRect, gap: Double, portrait: Bool) -> CGRect? {
        guard frames.count == 2, !SplitReflow.stacked(frames), usable.width > 0, usable.height > 0 else { return nil }
        let axis: BalancerAxis = portrait ? .vertical : .horizontal
        let slack = gap + SplitReflow.slack
        let cBounds = axis.cross(usable)
        let fullFlags = frames.map { frame -> Bool in
            let c = axis.cross(frame)
            return abs(c.lo - cBounds.lo) <= slack && abs(c.hi - cBounds.hi) <= slack
        }
        guard fullFlags.filter({ $0 }).count == 1, let halfIndex = fullFlags.firstIndex(of: false) else { return nil }
        let half = frames[halfIndex]
        let pSpan = axis.primary(half)
        let cSpan = axis.cross(half)
        guard let complementary = complementaryBand(for: cSpan, within: cBounds, gap: gap, slack: slack),
              complementary.length >= SplitReflow.minimumSide else { return nil }
        let slot = axis.rect(primary: pSpan, cross: complementary)
        guard !SplitReflow.stacked(frames + [slot]) else { return nil }
        return slot
    }

    /// True when every closed window shared a multi-cell stacked track with at least one surviving window.
    public static func isCornerClose(survivors: [CGRect], closed: [CGRect],
                                     usable: CGRect, gap: Double, portrait: Bool) -> Bool {
        guard !survivors.isEmpty, !closed.isEmpty else { return false }
        let preClose = survivors + closed
        let axis = detectOrientation(frames: preClose, usable: usable, gap: gap, portrait: portrait)
        let tracks = parseTracks(preClose.enumerated().map { ($0.offset, $0.element) }, axis: axis)
        let closedIndices = Set(survivors.count..<preClose.count)
        let closedTracks = tracks.filter { track in track.cells.contains { closedIndices.contains($0.index) } }
        guard !closedTracks.isEmpty else { return false }
        return closedTracks.allSatisfy { track in track.cells.contains { !closedIndices.contains($0.index) } }
    }

    /// Rebalances `survivors` after `closed` leaves the display, eliminating stranded corners and gaps.
    /// Supports both column-primary and row-primary layouts (e.g. Top Half over side-by-side Bottom windows).
    public static func rebalanceAfterClose(
        survivors: [CGRect], closed: [CGRect], usable: CGRect, gap: Double, portrait: Bool
    ) -> CloseRebalancePlan? {
        guard !survivors.isEmpty, !closed.isEmpty, usable.width > 0, usable.height > 0,
              gap.isFinite, gap >= 0 else { return nil }

        // Case B3: Closing down to a single survivor — always expand a lone survivor cleanly to fill `usable`.
        if survivors.count == 1 {
            let inTrack = isCornerClose(survivors: survivors, closed: closed, usable: usable, gap: gap, portrait: portrait)
            return CloseRebalancePlan(frames: [usable], inTrackCornerClose: inTrack)
        }

        let preClose = survivors + closed
        let axis = detectOrientation(frames: preClose, usable: usable, gap: gap, portrait: portrait)
        let pBounds = axis.primary(usable)
        let cBounds = axis.cross(usable)
        let tracks = parseTracks(preClose.enumerated().map { ($0.offset, $0.element) }, axis: axis)
        let closedIndices = Set(survivors.count..<preClose.count)

        let affectedTracks = tracks.filter { track in track.cells.contains { closedIndices.contains($0.index) } }
        let allInTrack = !affectedTracks.isEmpty
            && affectedTracks.allSatisfy { track in track.cells.contains { !closedIndices.contains($0.index) } }

        // Case B1: Every closed window shared a multi-cell track with at least one survivor.
        // Expand only the surviving cell(s) in each affected track; leave all other tracks undisturbed.
        if allInTrack {
            var result = survivors
            for track in affectedTracks {
                let remaining = track.cells.filter { !closedIndices.contains($0.index) }
                guard !remaining.isEmpty else { continue }
                let crossBudget = cBounds.length - gap * Double(remaining.count - 1)
                let minCross = min(SplitReflow.minimumSide, crossBudget / Double(remaining.count))
                let heights = allocateProportionally(weights: remaining.map { max($0.weight, 1) },
                                                     budget: crossBudget, minimum: minCross)
                var cursor = cBounds.lo
                for (i, cell) in remaining.enumerated() {
                    let h = heights[i]
                    result[cell.index] = axis.rect(primary: track.span, cross: Interval(lo: cursor, hi: cursor + h))
                    cursor += h + gap
                }
            }
            if !SplitReflow.stacked(result),
               LearnedSplit.coverage(of: result, in: usable, gap: gap) >= fullCoverageThreshold {
                return CloseRebalancePlan(frames: result, inTrackCornerClose: true)
            }
        }

        // Case B2: One or more whole tracks emptied (including closing a lone half-height corner window),
        // or the pre-close layout already contained gaps/irregular corners.
        // Drop empty tracks, expand every surviving track's cells to 100% cross extent, and scale track widths
        // proportionally to cover 100% of `usable` with zero gaps.
        let survivingTracks: [BalancerTrack] = tracks.compactMap { track in
            let remaining = track.cells.filter { !closedIndices.contains($0.index) }
            guard !remaining.isEmpty else { return nil }
            return BalancerTrack(span: track.span, cells: remaining)
        }
        guard !survivingTracks.isEmpty else { return nil }

        // If a row-primary layout (e.g. Top Full / Bottom A | Bottom B) just lost its full-width Top row,
        // the surviving bottom cells are side-by-side columns and should expand vertically to full height!
        if survivingTracks.count == 1 && survivingTracks[0].cells.count == survivors.count {
            let track = survivingTracks[0]
            let crossBudget = cBounds.length - gap * Double(track.cells.count - 1)
            let minCross = min(SplitReflow.minimumSide, crossBudget / Double(track.cells.count))
            let spans = allocateProportionally(weights: track.cells.map { max($0.weight, 1) },
                                               budget: crossBudget, minimum: minCross)
            var result = survivors
            var cursor = cBounds.lo
            for (i, cell) in track.cells.enumerated() {
                result[cell.index] = axis.rect(primary: pBounds, cross: Interval(lo: cursor, hi: cursor + spans[i]))
                cursor += spans[i] + gap
            }
            return SplitReflow.stacked(result) ? nil : CloseRebalancePlan(frames: result, inTrackCornerClose: allInTrack)
        }

        let primaryBudget = pBounds.length - gap * Double(survivingTracks.count - 1)
        let minPrimary = min(SplitReflow.minimumSide, primaryBudget / Double(survivingTracks.count))
        let widths = allocateProportionally(weights: survivingTracks.map { max($0.span.length, 1) },
                                            budget: primaryBudget, minimum: minPrimary)
        var result = survivors
        var pCursor = pBounds.lo
        for (tIndex, track) in survivingTracks.enumerated() {
            let w = widths[tIndex]
            let pSpan = Interval(lo: pCursor, hi: pCursor + w)
            let crossBudget = cBounds.length - gap * Double(track.cells.count - 1)
            let minCross = min(SplitReflow.minimumSide, crossBudget / Double(track.cells.count))
            let heights = allocateProportionally(weights: track.cells.map { max($0.weight, 1) },
                                                 budget: crossBudget, minimum: minCross)
            var cCursor = cBounds.lo
            for (cIndex, cell) in track.cells.enumerated() {
                result[cell.index] = axis.rect(primary: pSpan, cross: Interval(lo: cCursor, hi: cCursor + heights[cIndex]))
                cCursor += heights[cIndex] + gap
            }
            pCursor += w + gap
        }
        guard !SplitReflow.stacked(result) else { return nil }
        return CloseRebalancePlan(frames: result, inTrackCornerClose: allInTrack)
    }
}
