import CoreGraphics

/// A group layout, with one target per input window and dimensions for the whole arrangement.
public struct GroupTilingPlan: Equatable, Sendable {
    public let frames: [CGRect]
    public let columns: Int
    public let rows: Int
    public let usesFullHeightSide: Bool

    public var isGrid: Bool { columns > 1 && rows > 1 }
}

/// Fits groups within the display's own limits. Ring columns are used for single-window selection.
public enum GroupTiling {
    public static func minimumTileSize(on display: DisplayContext) -> CGSize {
        let group = display.profile.groupLayout ?? .defaults
        return CGSize(width: group.minimumTileWidth, height: group.minimumTileHeight)
    }

    public static func capacity(on display: DisplayContext) -> Int {
        guard let space = Space(on: display) else { return 0 }
        return space.capacity
    }

    public static func plan(for current: [CGRect], display: DisplayContext, evenly: Bool = false) -> GroupTilingPlan? {
        guard !current.isEmpty, let space = Space(on: display), current.count <= space.capacity,
              let shape = shape(for: current.count, in: space) else { return nil }
        return makePlan(for: current, shape: shape, in: space, evenly: evenly)
    }

    /// Multi-row grid plan for `current` when a single line cannot satisfy every app's minimum size.
    /// Returns nil when `preference == .sideBySide`, fewer than 3 windows are present, or no grid fits.
    public static func gridPlan(for current: [CGRect], display: DisplayContext, evenly: Bool = false) -> GroupTilingPlan? {
        guard current.count > 2, let space = Space(on: display),
              space.settings.preference != .sideBySide, current.count <= space.capacity,
              let shape = bestGrid(for: current.count, in: space) else { return nil }
        return makePlan(for: current, shape: shape, in: space, evenly: evenly)
    }

    private static func makePlan(for current: [CGRect], shape: Shape, in space: Space, evenly: Bool) -> GroupTilingPlan {
        let slots = space.slots(in: shape)
        let isGrid = shape.columns > 1 && shape.rows > 1
        let usesFullHeightSide = isGrid && !evenly && !space.portrait && shape.rows == 2 && shape.cells - current.count == 1
        let frames: [CGRect]
        if !isGrid {
            frames = assignLine(slots, to: current, vertical: shape.rows > 1)
        } else if usesFullHeightSide {
            frames = assignMixedGrid(slots, shape: shape, to: current, space: space)
        } else {
            frames = assignGrid(slots, to: current)
        }
        return GroupTilingPlan(frames: frames, columns: shape.columns, rows: shape.rows,
                               usesFullHeightSide: usesFullHeightSide)
    }

    /// A group can land a little short when the app rounds its size to whole points.
    public static func preservesMinimumTileSize(_ frames: [CGRect], on display: DisplayContext,
                                                tolerance: Double = 2) -> Bool {
        guard !frames.isEmpty, frames.allSatisfy({
            $0.width.isFinite && $0.height.isFinite && $0.width > 0 && $0.height > 0
        }) else { return false }
        if frames.count == 1 { return true }
        guard let space = Space(on: display), space.columns > 0, space.rows > 0 else { return false }
        let slack = CGFloat(tolerance.isFinite ? max(0, tolerance) : 0)
        let width = CGFloat(space.settings.minimumTileWidth)
        let height = CGFloat(space.settings.minimumTileHeight)
        return frames.allSatisfy { $0.width + slack >= width && $0.height + slack >= height }
    }

    /// Learned slots need not use equal cells, and may be narrower than the minimum tile: the person chose that size.
    /// They still need a usable size, no overlap, and no more windows, columns or rows than automatic tiling allows.
    public static func acceptsLearnedFrames(_ frames: [CGRect], on display: DisplayContext) -> Bool {
        let floor = SplitReflow.minimumSide - 2
        guard let space = Space(on: display), !frames.isEmpty, frames.count <= space.capacity,
              frames.allSatisfy({ $0.width.isFinite && $0.height.isFinite && $0.width > 0 && $0.height > 0 }),
              frames.count == 1 || frames.allSatisfy({ $0.width >= floor && $0.height >= floor }),
              frames.allSatisfy({ space.usable.insetBy(dx: -2, dy: -2).contains($0) }) else { return false }
        if frames.count == 1 { return true }
        guard frames.indices.allSatisfy({ i in
            !frames.dropFirst(i + 1).contains {
                let overlap = frames[i].intersection($0)
                return overlap.width > 2 && overlap.height > 2
            }
        }) else { return false }

        // Count lanes across each occupied strip. A full-height tile occupies one column across both rows.
        func widestStrip(_ lower: KeyPath<CGRect, CGFloat>, _ upper: KeyPath<CGRect, CGFloat>) -> Int {
            let starts = frames.map { $0[keyPath: lower] }.sorted()
            return starts.map { edge in
                frames.count { frame in frame[keyPath: lower] <= edge && frame[keyPath: upper] > edge + 2 }
            }.max() ?? 0
        }
        let columns = space.settings.preference == .sideBySide && space.portrait ? 1 : space.columns
        let rows = space.settings.preference == .sideBySide && !space.portrait ? 1 : space.rows
        return widestStrip(\.minY, \.maxY) <= columns && widestStrip(\.minX, \.maxX) <= rows
    }

    private static func shape(for count: Int, in space: Space) -> Shape? {
        if count == 1 { return Shape(columns: 1, rows: 1) }
        let primary = space.portrait ? Shape(columns: 1, rows: count) : Shape(columns: count, rows: 1)
        let perpendicular = space.portrait ? Shape(columns: count, rows: 1) : Shape(columns: 1, rows: count)
        let line = space.fits(primary) ? primary : nil
        if space.settings.preference == .sideBySide { return line }
        if let line, count == 2 || space.settings.preference == .automatic { return line }
        if count > 2, let grid = bestGrid(for: count, in: space) { return grid }
        return line ?? (space.fits(perpendicular) ? perpendicular : nil)
    }

    private static func bestGrid(for count: Int, in space: Space) -> Shape? {
        guard space.columns >= 2, space.rows >= 2 else { return nil }
        return (2...space.rows).compactMap { rows -> Shape? in
            // For this row count, a wider grid would only add unused slots.
            let columns = max(2, (count + rows - 1) / rows)
            return columns <= space.columns ? Shape(columns: columns, rows: rows) : nil
        }
        .min {
            if $0.cells != $1.cells { return $0.cells < $1.cells }
            return space.portrait ? $0.rows > $1.rows : $0.columns > $1.columns
        }
    }

    private static func assignLine(_ slots: [CGRect], to current: [CGRect], vertical: Bool) -> [CGRect] {
        // The default axis matches the app's existing screen order. A perpendicular layout uses its own axis.
        let order = current.indices.sorted {
            let a = current[$0], b = current[$1]
            let (first, second) = vertical ? (-a.midY, -b.midY) : (a.minX, b.minX)
            let leading = first.isFinite ? first : .infinity
            let trailing = second.isFinite ? second : .infinity
            if leading != trailing { return leading < trailing }
            let (nextA, nextB) = vertical ? (a.minX, b.minX) : (-a.maxY, -b.maxY)
            let nextLeading = nextA.isFinite ? nextA : .infinity
            let nextTrailing = nextB.isFinite ? nextB : .infinity
            return nextLeading == nextTrailing ? $0 < $1 : nextLeading < nextTrailing
        }
        var frames = slots
        for (index, slot) in zip(order, slots) { frames[index] = slot }
        return frames
    }

    /// Places one full-height column on the chosen side and stacks the remaining windows up-and-down across the other
    /// columns so a partially filled 2-row grid (3 in 2×2, 5 in 3×2, 7 in 4×2, …) never leaves an empty corner.
    private static func assignMixedGrid(_ slots: [CGRect], shape: Shape, to current: [CGRect], space: Space) -> [CGRect] {
        let rows = shape.rows
        let leftFull = [space.wholeColumn(containing: slots[0])] + Array(slots.dropFirst(rows))
        let rightStart = (shape.columns - 1) * rows
        let rightFull = Array(slots.prefix(rightStart)) + [space.wholeColumn(containing: slots[rightStart])]
        switch space.settings.fullHeightSide {
        case .left:
            return assignSlots(leftFull, to: current).frames
        case .right:
            return assignSlots(rightFull, to: current).frames
        case .automatic:
            let first = assignSlots(leftFull, to: current)
            let second = assignSlots(rightFull, to: current)
            return second.cost < first.cost - 0.000_001 ? second.frames : first.frames
        }
    }

    private static func assignSlots(_ slots: [CGRect], to current: [CGRect]) -> (frames: [CGRect], cost: CGFloat) {
        if current.count <= 4 { return closestAssignment(to: current, slots: slots) }
        return optimalAssignment(to: current, slots: slots)
    }

    private static func assignGrid(_ slots: [CGRect], to current: [CGRect]) -> [CGRect] {
        assignSlots(slots, to: current).frames
    }

    /// Exact minimum-travel linear assignment (Hungarian / Kuhn-Munkres) for 5+ windows so windows never cross.
    private static func optimalAssignment(to current: [CGRect], slots: [CGRect]) -> (frames: [CGRect], cost: CGFloat) {
        let n = current.count
        let m = slots.count
        guard n > 0, m >= n else { return ([], .infinity) }
        let fallback = 1e15
        var cost = [[Double]](repeating: [Double](repeating: 0, count: m + 1), count: n + 1)
        for i in 1...n {
            for j in 1...m {
                let d = Double(distance(from: current[i - 1], to: slots[j - 1]))
                cost[i][j] = d.isFinite ? d : fallback
            }
        }
        var u = [Double](repeating: 0, count: n + 1)
        var v = [Double](repeating: 0, count: m + 1)
        var p = [Int](repeating: 0, count: m + 1)
        var way = [Int](repeating: 0, count: m + 1)
        for i in 1...n {
            p[0] = i
            var j0 = 0
            var minv = [Double](repeating: .infinity, count: m + 1)
            var used = [Bool](repeating: false, count: m + 1)
            repeat {
                used[j0] = true
                let i0 = p[j0]
                var delta = Double.infinity
                var j1 = 0
                for j in 1...m where !used[j] {
                    let cur = cost[i0][j] - u[i0] - v[j]
                    if cur < minv[j] {
                        minv[j] = cur
                        way[j] = j0
                    }
                    if minv[j] < delta || j1 == 0 {
                        delta = minv[j]
                        j1 = j
                    }
                }
                guard j1 != 0 else { break }
                for j in 0...m {
                    if used[j] {
                        u[p[j]] += delta
                        v[j] -= delta
                    } else {
                        minv[j] -= delta
                    }
                }
                j0 = j1
            } while p[j0] != 0
            repeat {
                let j1 = way[j0]
                p[j0] = p[j1]
                j0 = j1
            } while j0 != 0
        }
        var assignment = [Int](repeating: 0, count: n)
        for j in 1...m where p[j] > 0 { assignment[p[j] - 1] = j - 1 }
        let frames = assignment.map { slots[$0] }
        let total = zip(current, frames).reduce(CGFloat.zero) { $0 + distance(from: $1.0, to: $1.1) }
        return (frames, total)
    }

    private static func closestAssignment(to current: [CGRect], slots: [CGRect]) -> (frames: [CGRect], cost: CGFloat) {
        var best: [CGRect] = []
        var bestCost = CGFloat.infinity

        // Only the 2×2 layouts get an exact search, with at most 24 permutations.
        func assign(_ placed: [CGRect], remaining: [CGRect], cost: CGFloat) {
            guard best.isEmpty || cost < bestCost - 0.000_001 else { return }
            if placed.count == current.count {
                best = placed
                bestCost = cost
                return
            }
            let window = current[placed.count]
            for index in remaining.indices {
                var available = remaining
                let slot = available.remove(at: index)
                assign(placed + [slot], remaining: available, cost: cost + distance(from: window, to: slot))
            }
        }

        assign([], remaining: slots, cost: 0)
        return (best, bestCost)
    }

    private static func distance(from window: CGRect, to slot: CGRect) -> CGFloat {
        let dx = window.midX - slot.midX
        let dy = window.midY - slot.midY
        guard dx.isFinite, dy.isFinite else { return .infinity }
        return dx * dx + dy * dy
    }

    private struct Shape {
        let columns: Int
        let rows: Int
        var cells: Int { columns * rows }
    }

    private struct Space {
        let usable: CGRect
        let gap: CGFloat
        let settings: GroupLayoutSettings
        let portrait: Bool
        let columns: Int
        let rows: Int

        init?(on display: DisplayContext) {
            let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
            guard usable.width.isFinite, usable.height.isFinite, usable.minX.isFinite, usable.minY.isFinite,
                  usable.width > 0, usable.height > 0, display.profile.gap.isFinite else { return nil }
            self.usable = usable
            gap = max(0, display.profile.gap)
            settings = display.profile.groupLayout ?? .defaults
            portrait = display.range.isPortrait
            let minWidth = CGFloat(min(max(settings.minimumTileWidth, GroupLayoutSettings.tileWidthRange.lowerBound),
                                       GroupLayoutSettings.tileWidthRange.upperBound))
            let minHeight = CGFloat(min(max(settings.minimumTileHeight, GroupLayoutSettings.tileHeightRange.lowerBound),
                                        GroupLayoutSettings.tileHeightRange.upperBound))
            let maxCols = min(max(settings.maximumColumns, GroupLayoutSettings.columnsRange.lowerBound),
                              GroupLayoutSettings.columnsRange.upperBound)
            let maxRows = min(max(settings.maximumRows, GroupLayoutSettings.rowsRange.lowerBound),
                              GroupLayoutSettings.rowsRange.upperBound)
            columns = Self.fittingCells(in: usable.width, gap: gap, minimum: minWidth, limit: maxCols)
            rows = Self.fittingCells(in: usable.height, gap: gap, minimum: minHeight, limit: maxRows)
        }

        var capacity: Int {
            guard columns > 0, rows > 0 else { return 1 }
            if settings.preference == .sideBySide { return portrait ? rows : columns }
            return columns * rows
        }

        func fits(_ shape: Shape) -> Bool { shape.columns <= columns && shape.rows <= rows }

        func slots(in shape: Shape) -> [CGRect] {
            let width = (usable.width - CGFloat(shape.columns - 1) * gap) / CGFloat(shape.columns)
            let height = (usable.height - CGFloat(shape.rows - 1) * gap) / CGFloat(shape.rows)
            func frame(column: Int, row: Int) -> CGRect {
                CGRect(x: usable.minX + CGFloat(column) * (width + gap),
                       y: usable.maxY - height - CGFloat(row) * (height + gap),
                       width: width, height: height)
            }
            if portrait {
                return (0..<shape.rows).flatMap { row in (0..<shape.columns).map { frame(column: $0, row: row) } }
            }
            return (0..<shape.columns).flatMap { column in (0..<shape.rows).map { frame(column: column, row: $0) } }
        }

        func wholeColumn(containing slot: CGRect) -> CGRect {
            CGRect(x: slot.minX, y: usable.minY, width: slot.width, height: usable.height)
        }

        private static func fittingCells(in extent: CGFloat, gap: CGFloat, minimum: CGFloat, limit: Int) -> Int {
            let fit = (extent + gap) / (minimum + gap)
            guard fit.isFinite else { return 0 }
            return Int(min(fit, CGFloat(limit)))
        }
    }
}
