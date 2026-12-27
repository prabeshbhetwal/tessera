/// Inclusive 0-based column range plus a vertical band.
public struct ColumnSpan: Equatable, Sendable {
    public let columns: ClosedRange<Int>
    public let band: Band

    public init(columns: ClosedRange<Int>, band: Band) {
        self.columns = columns
        self.band = band
    }
}

/// What the user is currently pointing at.
public enum Selection: Equatable, Sendable {
    case none
    case wedge(index: Int, action: WindowAction)
    case span(display: DisplayID, span: ColumnSpan)
}
