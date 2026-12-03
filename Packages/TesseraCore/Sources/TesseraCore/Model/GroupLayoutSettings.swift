public enum GroupLayoutPreference: String, Codable, CaseIterable, Sendable {
    case automatic, sideBySide, preferGrid
}

public enum GroupLayoutSide: String, Codable, CaseIterable, Sendable {
    case automatic, left, right
}

/// Per-display constraints for arranging a group of windows.
public struct GroupLayoutSettings: Codable, Equatable, Sendable {
    public static let tileWidthRange: ClosedRange<Double> = 200...2400
    public static let tileHeightRange: ClosedRange<Double> = 160...1600
    public static let columnsRange: ClosedRange<Int> = 1...16
    public static let rowsRange: ClosedRange<Int> = 1...4
    public static let defaults = GroupLayoutSettings()

    public var preference: GroupLayoutPreference
    public var minimumTileWidth: Double
    public var minimumTileHeight: Double
    public var maximumColumns: Int
    public var maximumRows: Int
    public var fullHeightSide: GroupLayoutSide

    public init(preference: GroupLayoutPreference = .automatic, minimumTileWidth: Double = 640,
                minimumTileHeight: Double = 400, maximumColumns: Int = 8, maximumRows: Int = 3,
                fullHeightSide: GroupLayoutSide = .automatic) {
        self.preference = preference
        self.minimumTileWidth = minimumTileWidth
        self.minimumTileHeight = minimumTileHeight
        self.maximumColumns = maximumColumns
        self.maximumRows = maximumRows
        self.fullHeightSide = fullHeightSide
    }

    private enum CodingKeys: String, CodingKey {
        case preference, minimumTileWidth, minimumTileHeight, maximumColumns, maximumRows, fullHeightSide
    }

    /// Partial overrides use the defaults for fields they do not specify. Unreadable fields are repaired
    /// by the settings loader alongside the rest of the profile.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self.defaults
        self.init(
            preference: try values.decodeIfPresent(GroupLayoutPreference.self, forKey: .preference) ?? defaults.preference,
            minimumTileWidth: try values.decodeIfPresent(Double.self, forKey: .minimumTileWidth) ?? defaults.minimumTileWidth,
            minimumTileHeight: try values.decodeIfPresent(Double.self, forKey: .minimumTileHeight) ?? defaults.minimumTileHeight,
            maximumColumns: try values.decodeIfPresent(Int.self, forKey: .maximumColumns) ?? defaults.maximumColumns,
            maximumRows: try values.decodeIfPresent(Int.self, forKey: .maximumRows) ?? defaults.maximumRows,
            fullHeightSide: try values.decodeIfPresent(GroupLayoutSide.self, forKey: .fullHeightSide) ?? defaults.fullHeightSide)
    }
}
