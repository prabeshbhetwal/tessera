import Foundation

extension SavedDesk {
    /// Which old window each new one is: the same window, or for an app that has started again since, the nearest place
    /// one of its windows had. An app still running has a new window then, not an old one.
    static func pairs(_ new: [Window], _ old: [Window]) -> [(new: Int, old: Int)] {
        var pairs: [(new: Int, old: Int)] = [], left = old
        var indices = Array(old.indices)
        func take(_ position: Int, for index: Int) {
            pairs.append((index, indices[position]))
            left.remove(at: position)
            indices.remove(at: position)
        }
        for (index, window) in new.enumerated() where window.identity != nil {
            if let position = left.firstIndex(where: {
                $0.identity == window.identity && $0.place.bundleID == window.place.bundleID
                    && ($0.started == nil || window.started == nil || $0.started == window.started)
            }) { take(position, for: index) }
        }
        let same = Set(pairs.map(\.new))
        for (index, window) in new.enumerated() where !same.contains(index) {
            let near = left.indices.filter {
                left[$0].place.bundleID == window.place.bundleID
                    && (left[$0].pid == nil || left[$0].pid != window.pid
                        || (left[$0].started != nil && window.started != nil && left[$0].started != window.started))
            }
            guard let position = near.min(by: {
                window.place.distance(to: left[$0].place) < window.place.distance(to: left[$1].place)
            }) else { continue }
            take(position, for: index)
        }
        return pairs
    }

    /// A window both know has gone to another display, or an edge of it has moved by more than 1% of the usable area.
    /// Opening or closing windows, or rounding, isn't a different arrangement.
    public func differs(from other: SavedDesk) -> Bool {
        Self.pairs(windows, other.windows).contains { windows[$0.new].place.distance(to: other.windows[$0.old].place) > 0.01 }
    }
}

extension WindowPlace {
    /// The furthest any edge is from the other's, as a share of the usable area. Another display is further than any edge.
    func distance(to other: WindowPlace) -> Double {
        guard display == other.display else { return 100 }
        let a = rect, b = other.rect
        return max(abs(a.x - b.x), abs(a.y - b.y), abs(a.x + a.width - b.x - b.width), abs(a.y + a.height - b.y - b.height))
    }
}

/// Which remembered arrangement a press of Restore My Desk means.
public enum DeskChoice: Equatable, Sendable {
    /// The newest that would move something, or the next one back from the last one restored.
    case restore(SavedDesk, ArrangePlan)
    /// Nothing remembered would move a window. The plan is the newest one's.
    case inPlace(SavedDesk, ArrangePlan)
    /// There is nothing different further back than this one, which was restored last. Not `isInPlace` when a window of it
    /// isn't in its place: it never got there, was skipped, or is away.
    case oldest(SavedDesk, isInPlace: Bool)

    /// `history` is newest first; `last` is the `SavedDesk.id` restored last, with nothing moved since. `again` tries that
    /// one once more before going further back. `nil` when nothing is remembered.
    public init?(_ history: [SavedDesk], after last: String?, again: Bool = false, plan: (SavedDesk) -> ArrangePlan) {
        guard let newest = history.first else { return nil }
        let current = last.flatMap { id in history.firstIndex { $0.id == id } }
        for desk in history.dropFirst(current.map { again ? $0 : $0 + 1 } ?? 0) {
            let plan = plan(desk)
            if !plan.moves.isEmpty {
                self = .restore(desk, plan)
                return
            }
        }
        self = current.map { .oldest(history[$0], isInPlace: plan(history[$0]).isInPlace) } ?? .inPlace(newest, plan(newest))
    }
}
