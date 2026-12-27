/// Plain-language names for a cycle step, matching the Cycles editor: −1 reads "1 from the right".
extension Target {
    /// Used by the Cycles Live Preview caption and its VoiceOver announcements.
    public var previewSummary: String {
        switch self {
        case .action(let action):
            return action.displayName
        case .span(let columns, let band):
            let low = columns.lowerBound, high = columns.upperBound
            let cols: String
            if low == high {
                cols = "Column \(Self.columnName(low))"
            } else if low > 0 {
                cols = "Columns \(low)…\(high)"
            } else {
                cols = "Columns \(Self.columnName(low)) to \(Self.columnName(high))"
            }
            return band == .full ? cols : "\(cols), \(band.rawValue)"
        }
    }

    private static func columnName(_ column: Int) -> String {
        column < 0 ? "\(column.magnitude) from the right" : "\(column)"
    }
}
