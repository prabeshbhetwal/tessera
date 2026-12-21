import CoreGraphics

/// Realistic per-display group tiling bounds derived from a display's usable dimensions and minimum tile size.
public struct DisplayTilingLimits: Equatable, Sendable {
    /// Maximum side-by-side columns the display's usable width can realistically fit (1...16).
    public let maxColumns: Int
    /// Maximum stacked rows the display's usable height can realistically fit (1...4).
    public let maxRows: Int
    /// Effective columns after clamping the user's `maximumColumns` preference to `maxColumns`.
    public let effectiveColumns: Int
    /// Effective rows after clamping the user's `maximumRows` preference to `maxRows`.
    public let effectiveRows: Int
    /// Maximum windows that fit in a single line (columns on landscape, rows on portrait).
    public let sideBySideCapacity: Int
    /// Maximum windows that fit in a multi-row grid (`effectiveColumns * effectiveRows`).
    public let gridCapacity: Int
    public let isPortrait: Bool

    public init(maxColumns: Int, maxRows: Int, effectiveColumns: Int, effectiveRows: Int,
                sideBySideCapacity: Int, gridCapacity: Int, isPortrait: Bool) {
        self.maxColumns = maxColumns
        self.maxRows = maxRows
        self.effectiveColumns = effectiveColumns
        self.effectiveRows = effectiveRows
        self.sideBySideCapacity = sideBySideCapacity
        self.gridCapacity = gridCapacity
        self.isPortrait = isPortrait
    }

    /// Plain-English (Australian) capacity summary for Settings › Displays › Group tiling.
    public func summary(preference: GroupLayoutPreference) -> String {
        let linePhrase = isPortrait ? "top to bottom" : "side by side"
        let multiTrack = isPortrait ? maxColumns > 1 : maxRows > 1
        guard multiTrack, gridCapacity > sideBySideCapacity else {
            return "Fits up to \(sideBySideCapacity) \(linePhrase) on this display."
        }
        if preference == .sideBySide {
            return "Fits up to \(sideBySideCapacity) \(linePhrase). Switch to Automatic or Prefer a grid to stack up to \(gridCapacity)."
        }
        return "Fits up to \(sideBySideCapacity) \(linePhrase), or up to \(gridCapacity) in a \(effectiveColumns)×\(effectiveRows) grid."
    }
}

extension GroupTiling {
    /// Realistic tiling limits for `display`, using `layout` (or the display's active group layout / defaults).
    public static func limits(on display: DisplayContext, layout: GroupLayoutSettings? = nil) -> DisplayTilingLimits {
        let settings = layout ?? display.profile.groupLayout ?? .defaults
        let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
        let portrait = display.range.isPortrait
        guard usable.width.isFinite, usable.height.isFinite, usable.width > 0, usable.height > 0,
              display.profile.gap.isFinite else {
            return DisplayTilingLimits(maxColumns: 1, maxRows: 1, effectiveColumns: 1, effectiveRows: 1,
                                       sideBySideCapacity: 1, gridCapacity: 1, isPortrait: portrait)
        }
        let gap = max(0, display.profile.gap)
        let minWidth = CGFloat(min(max(settings.minimumTileWidth, GroupLayoutSettings.tileWidthRange.lowerBound),
                                   GroupLayoutSettings.tileWidthRange.upperBound))
        let minHeight = CGFloat(min(max(settings.minimumTileHeight, GroupLayoutSettings.tileHeightRange.lowerBound),
                                    GroupLayoutSettings.tileHeightRange.upperBound))
        let rawCols = fitting(in: usable.width, gap: gap, minimum: minWidth,
                              limit: GroupLayoutSettings.columnsRange.upperBound)
        let rawRows = fitting(in: usable.height, gap: gap, minimum: minHeight,
                              limit: GroupLayoutSettings.rowsRange.upperBound)
        guard rawCols > 0, rawRows > 0 else {
            return DisplayTilingLimits(maxColumns: 1, maxRows: 1, effectiveColumns: 1, effectiveRows: 1,
                                       sideBySideCapacity: 1, gridCapacity: 1, isPortrait: portrait)
        }
        let maxCols = rawCols
        let maxRows = rawRows
        let configuredCols = min(max(settings.maximumColumns, 1), GroupLayoutSettings.columnsRange.upperBound)
        let configuredRows = min(max(settings.maximumRows, 1), GroupLayoutSettings.rowsRange.upperBound)
        let effectiveCols = min(configuredCols, maxCols)
        let effectiveRows = min(configuredRows, maxRows)
        let sideBySide = portrait ? effectiveRows : effectiveCols
        let grid = max(sideBySide, effectiveCols * effectiveRows)
        return DisplayTilingLimits(maxColumns: maxCols, maxRows: maxRows,
                                   effectiveColumns: effectiveCols, effectiveRows: effectiveRows,
                                   sideBySideCapacity: sideBySide, gridCapacity: grid, isPortrait: portrait)
    }

    private static func fitting(in extent: CGFloat, gap: CGFloat, minimum: CGFloat, limit: Int) -> Int {
        let fit = (extent + gap) / (minimum + gap)
        guard fit.isFinite, fit >= 1 else { return 0 }
        return Int(min(fit, CGFloat(limit)))
    }
}
