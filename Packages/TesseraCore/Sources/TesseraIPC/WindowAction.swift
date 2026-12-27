/// Vertical band within a column (point mode).
public enum Band: String, Codable, Sendable {
    case full, top, bottom
}

/// Display-relative actions assignable to ring wedges.
public enum WindowAction: String, Codable, CaseIterable, Sendable {
    case maximize, center
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeftQuarter, topRightQuarter, bottomLeftQuarter, bottomRightQuarter

    public var displayName: String {
        switch self {
        case .maximize: "Maximise"
        case .center: "Centre"
        case .leftHalf: "Left half"
        case .rightHalf: "Right half"
        case .topHalf: "Top half"
        case .bottomHalf: "Bottom half"
        case .topLeftQuarter: "Top-left quarter"
        case .topRightQuarter: "Top-right quarter"
        case .bottomLeftQuarter: "Bottom-left quarter"
        case .bottomRightQuarter: "Bottom-right quarter"
        }
    }
}
