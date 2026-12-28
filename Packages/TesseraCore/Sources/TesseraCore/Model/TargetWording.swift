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

extension ColumnSpan {
    /// "Row 1" or "Rows 1…2", counted from the top, for a portrait display: its spans are full-width rows and the band
    /// has no effect there.
    public var rowSummary: String {
        let low = columns.lowerBound + 1, high = columns.upperBound + 1
        return low == high ? "Row \(low)" : "Rows \(low)…\(high)"
    }
}
