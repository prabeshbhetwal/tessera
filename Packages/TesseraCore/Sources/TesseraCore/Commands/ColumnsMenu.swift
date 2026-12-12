/// The menu bar's Columns submenu for one display: only the counts that display allows, the current one ticked,
/// and One More / One Fewer greyed at the ends of the range, so no item quietly does something else.
public enum ColumnsMenu {
    public struct Entry: Equatable, Sendable {
        public let title: String
        public let change: ColumnChange
        public let enabled: Bool
        public let checked: Bool
    }

    /// The step items, then one item per count in `range`. Adapts wording to rows on portrait displays.
    public static func entries(range: ClosedRange<Int>, current: Int, portrait: Bool = false) -> [Entry] {
        let singular = portrait ? "Row" : "Column"
        let plural = portrait ? "Rows" : "Columns"
        return [Entry(title: "One More \(singular)", change: .delta(1), enabled: current < range.upperBound, checked: false),
                Entry(title: "One Fewer \(singular)", change: .delta(-1), enabled: current > range.lowerBound, checked: false)]
            + range.map { count in
                Entry(title: count == 1 ? "1 \(singular)" : "\(count) \(plural)", change: .set(count),
                      enabled: true, checked: count == current)
            }
    }
}
