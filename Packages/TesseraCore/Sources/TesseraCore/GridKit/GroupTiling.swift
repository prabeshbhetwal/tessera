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
        let frames = assignGrid(slots, to: current)
        let cost = zip(current, frames).reduce(CGFloat.zero) { $0 + distance(from: $1.0, to: $1.1) }
        return (frames, cost)
    }

    private static func assignGrid(_ slots: [CGRect], to current: [CGRect]) -> [CGRect] {
        if current.count <= 4 { return closestAssignment(to: current, slots: slots).frames }

        // Prefer the closest pair anywhere on the display. In particular, a window already in a cell keeps it.
        // A deterministic tie order also fills the cells consistently when every window starts in a pile.
        let pairs = current.indices.flatMap { window in
            slots.indices.map { slot in
                (window: window, slot: slot, cost: distance(from: current[window], to: slots[slot]))
            }
        }
        .sorted {
            if $0.cost != $1.cost { return $0.cost < $1.cost }
            if $0.window != $1.window { return $0.window < $1.window }
            return $0.slot < $1.slot
        }
        var frames = Array(repeating: CGRect.zero, count: current.count)
        var availableWindows = Set(current.indices)
        var availableSlots = Set(slots.indices)
        for pair in pairs where availableWindows.contains(pair.window) && availableSlots.contains(pair.slot) {
            frames[pair.window] = slots[pair.slot]
            availableWindows.remove(pair.window)
            availableSlots.remove(pair.slot)
            if availableWindows.isEmpty { break }
        }
        return frames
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
            if GroupLayoutSettings.tileWidthRange.contains(settings.minimumTileWidth),
               GroupLayoutSettings.tileHeightRange.contains(settings.minimumTileHeight),
               GroupLayoutSettings.columnsRange.contains(settings.maximumColumns),
               GroupLayoutSettings.rowsRange.contains(settings.maximumRows) {
                columns = Self.fittingCells(in: usable.width, gap: gap,
                                           minimum: CGFloat(settings.minimumTileWidth), limit: settings.maximumColumns)
                rows = Self.fittingCells(in: usable.height, gap: gap,
                                        minimum: CGFloat(settings.minimumTileHeight), limit: settings.maximumRows)
            } else {
                columns = 0
                rows = 0
            }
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
