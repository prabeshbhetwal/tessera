import CoreGraphics

/// An overflow arrangement for a landscape display that can fit two columns.
public enum CompactTiling {
    /// The usual column limit, with room for a second band when four quarters have usable area.
    public static func capacity(on display: DisplayContext) -> Int {
        let limit = max(1, display.range.maxCols)
        guard limit < 4, quarters(on: display) != nil else { return limit }
        return 4
    }

    /// One target per input window. Nil leaves the ordinary row or portrait column layout in charge.
    public static func frames(for current: [CGRect], display: DisplayContext, evenly: Bool = false) -> [CGRect]? {
        let count = current.count
        guard (3...4).contains(count), count > display.range.maxCols,
              let quarters = quarters(on: display) else { return nil }

        let layouts: [[CGRect]]
        if count == 4 {
            layouts = [quarters]
        } else if evenly {
            layouts = quarters.indices.reversed().map { omitted in
                var visible = quarters
                visible.remove(at: omitted)
                return visible
            }
        } else {
            layouts = [
                [frame(.leftHalf, on: display), quarters[2], quarters[3]],
                [quarters[0], quarters[1], frame(.rightHalf, on: display)],
            ]
        }
        return closestAssignment(to: current, layouts: layouts)
    }

    private static func quarters(on display: DisplayContext) -> [CGRect]? {
        guard !display.range.isPortrait, display.range.maxCols >= 2 else { return nil }
        let actions: [WindowAction] = [.topLeftQuarter, .bottomLeftQuarter, .topRightQuarter, .bottomRightQuarter]
        let slots = actions.map { frame($0, on: display) }
        guard slots.allSatisfy({ $0.midX.isFinite && $0.midY.isFinite && $0.width > 0 && $0.height > 0 })
        else { return nil }
        return slots
    }

    private static func frame(_ action: WindowAction, on display: DisplayContext) -> CGRect {
        GridGeometry.frame(for: action, display: display, current: .zero)
    }

    /// Check each assignment; at most four windows are involved. Try column order first to break a tie.
    private static func closestAssignment(to current: [CGRect], layouts: [[CGRect]]) -> [CGRect] {
        var best: [CGRect] = []
        var bestCost = CGFloat.infinity

        func assign(_ placed: [CGRect], remaining: [CGRect], cost: CGFloat) {
            guard best.isEmpty || cost < bestCost - 0.000_001 else { return }
            guard !remaining.isEmpty else {
                best = placed
                bestCost = cost
                return
            }
            let window = current[placed.count]
            for index in remaining.indices {
                var available = remaining
                let slot = available.remove(at: index)
                let dx = window.midX - slot.midX
                let dy = window.midY - slot.midY
                let travel = dx.isFinite && dy.isFinite ? dx * dx + dy * dy : 0
                assign(placed + [slot], remaining: available, cost: cost + travel)
            }
        }

        for layout in layouts { assign([], remaining: layout, cost: 0) }
        return best
    }
}
