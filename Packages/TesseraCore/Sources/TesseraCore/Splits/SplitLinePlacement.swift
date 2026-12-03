import CoreGraphics

/// Refits a single row or column using sizes the apps actually accept. Each seam keeps the spacing
/// in the requested split, including deliberate insets and gaps. Windows remain in their assigned order.
public struct SplitLinePlacement {
    private let goals: [CGRect]
    private let vertical: Bool
    private let order: [Int]
    private let configuredMinimum: CGFloat?
    private var minimum: [CGFloat]
    private var maximum: [CGFloat]
    private static let tolerance: CGFloat = 2

    public init?(goals: [CGRect], minimumSize: CGSize? = nil) {
        guard goals.count > 1, goals.allSatisfy({ rect in
            !rect.isEmpty && !rect.isInfinite && [rect.minX, rect.maxX, rect.minY, rect.maxY].allSatisfy(\.isFinite)
        }) else { return nil }
        for vertical in [false, true] {
            let line = goals.map { Self.range($0, vertical: vertical) }
            let cross = goals.map { Self.range($0, vertical: !vertical) }
            let order = goals.indices.sorted { line[$0].lowerBound < line[$1].lowerBound }
            guard cross.allSatisfy({ abs($0.lowerBound - cross[0].lowerBound) <= Self.tolerance
                && abs($0.upperBound - cross[0].upperBound) <= Self.tolerance }),
                  zip(order, order.dropFirst()).allSatisfy({ line[$0].upperBound - line[$1].lowerBound <= 0.0001 }) else { continue }

            let floor = minimumSize.map { vertical ? $0.height : $0.width }
            if let floor, !floor.isFinite || floor <= 0 { return nil }
            self.goals = goals
            self.vertical = vertical
            self.order = order
            configuredMinimum = floor
            minimum = goals.map { floor ?? min(SplitReflow.minimumSide, vertical ? $0.height : $0.width) }
            maximum = Array(repeating: .infinity, count: goals.count)
            return
        }
        return nil
    }

    /// Records new bounds from this pass, then fits every member together. A window larger than requested
    /// establishes a minimum and may still grow; one smaller than requested establishes a maximum.
    /// Nil means the accepted sizes cannot cover the original line without overlap or an extra gap.
    public mutating func fit(requested: [CGRect], landed: [CGRect]) -> [CGRect]? {
        guard requested.count == goals.count, landed.count == goals.count else { return nil }
        let lengths = goals.map(length)
        for index in order {
            let actual = length(landed[index]), target = length(requested[index])
            if actual > target + Self.tolerance { minimum[index] = max(minimum[index], actual) }
            if actual < target - Self.tolerance {
                if let configuredMinimum {
                    // An app may round a request for the configured minimum down by a point or two.
                    let accepted = actual >= configuredMinimum - Self.tolerance ? max(actual, configuredMinimum) : actual
                    maximum[index] = min(maximum[index], accepted)
                } else {
                    maximum[index] = min(maximum[index], actual)
                    // A saved line can still accommodate a window narrower than the ordinary follower limit.
                    minimum[index] = min(minimum[index], actual)
                }
            }
            guard minimum[index] <= maximum[index] else { return nil }
        }

        // Reserve enough space for the windows still to come. Clamp each requested seam to the range
        // that permits all remaining windows to fit. A distant seam stays put whenever possible.
        var suffixMin = Array(repeating: CGFloat.zero, count: order.count + 1)
        var suffixMax = suffixMin
        for position in order.indices.reversed() {
            suffixMin[position] = minimum[order[position]] + suffixMin[position + 1]
            suffixMax[position] = maximum[order[position]] + suffixMax[position + 1]
        }
        var remaining = lengths.reduce(0, +)
        var result = landed
        var cursor = start(goals[order[0]])
        for (position, index) in order.enumerated() {
            let least = max(minimum[index], remaining - suffixMax[position + 1])
            let most = min(maximum[index], remaining - suffixMin[position + 1])
            guard least <= most + 0.0001 else { return nil }
            let end = start(goals[index]) + lengths[index]
            let size = min(most, max(least, end - cursor))
            if vertical {
                result[index].origin.y = cursor
                result[index].size.height = size
            } else {
                result[index].origin.x = cursor
                result[index].size.width = size
            }
            remaining -= size
            if position + 1 < order.count { cursor += size + start(goals[order[position + 1]]) - end }
        }
        return result
    }

    /// Checks the outer edges and actual space either side of each seam. Seams may move to
    /// accommodate an app's size, but their requested spacing and the span of the line must hold.
    public func unfittedIndices(landed: [CGRect?]) -> Set<Int> {
        guard landed.count == goals.count else { return Set(goals.indices) }
        var unfitted = Set(landed.indices.filter { landed[$0] == nil })
        let first = order[0], last = order[order.count - 1]
        if let frame = landed[first], abs(start(frame) - start(goals[first])) > Self.tolerance { unfitted.insert(first) }
        if let frame = landed[last], abs(end(frame) - end(goals[last])) > Self.tolerance { unfitted.insert(last) }
        for (left, right) in zip(order, order.dropFirst()) {
            guard let a = landed[left], let b = landed[right] else { continue }
            let spacing = start(goals[right]) - end(goals[left])
            if abs(start(b) - end(a) - spacing) > Self.tolerance {
                unfitted.insert(left)
                unfitted.insert(right)
            }
        }
        return unfitted
    }

    private func end(_ rect: CGRect) -> CGFloat { vertical ? rect.maxY : rect.maxX }
    private func start(_ rect: CGRect) -> CGFloat { vertical ? rect.minY : rect.minX }
    private func length(_ rect: CGRect) -> CGFloat { vertical ? rect.height : rect.width }

    private static func range(_ rect: CGRect, vertical: Bool) -> ClosedRange<CGFloat> {
        vertical ? rect.minY...rect.maxY : rect.minX...rect.maxX
    }
}
