import Foundation

public enum SettingsError: LocalizedError, Equatable, Sendable {
    /// The associated text names the first problem found and is safe to show to the user.
    case invalid(String)

    public var errorDescription: String? {
        switch self { case .invalid(let message): message }
    }
}

extension RingSettings {
    /// Bring the pointing boundary out to the existing Ring when it was resized with pointing off.
    public mutating func setPointing(_ enabled: Bool) {
        pointing = enabled
        if !SettingsValidation.directionsReachable(self) {
            flickDistance = max(outerRadius, cancelRadius + 1).rounded(.up)
        }
    }
}

/// Structural checks applied to loaded, saved, exported and imported settings (plan C2).
/// Conditions are written in the positive form so NaN fails them.
public enum SettingsValidation {
    /// Highest schema this build can read. A higher version is rejected, never half-read.
    public static let currentSchemaVersion = 2
    /// Largest gap or padding, in points: the Displays pane's sliders stop here.
    public static let maxSpacing: Double = 40
    /// Most columns a display can have, the same limit as `SizingConstants.maxColumns`.
    public static let maxColumns = 16

    public static func validate(_ s: TesseraSettings) throws {
        func require(_ condition: Bool, _ message: @autoclosure () -> String) throws {
            if !condition { throw SettingsError.invalid(message()) }
        }
        func bounded(_ value: Double, _ range: ClosedRange<Double>, _ what: String) throws {
            try require(range.contains(value), "\(what) must be between \(range.lowerBound) and \(range.upperBound).")
        }
        func bounded(_ value: Int, _ range: ClosedRange<Int>, _ what: String) throws {
            try require(range.contains(value), "\(what) must be between \(range.lowerBound) and \(range.upperBound).")
        }
        func preview(_ value: PreviewSettings, prefix: String = "") throws {
            try fraction(value.opacity, prefix + "Preview fill opacity")
            try fraction(value.dimStrength, prefix + "Neighbour dim strength")
            try bounded(value.borderWidth, 0...SettingsGeometryLimits.maxBorderWidth, prefix + "Preview border width")
            try bounded(value.cornerRadius, 0...SettingsGeometryLimits.maxCornerRadius, prefix + "Preview corner radius")
            try bounded(value.springResponse, 0...SettingsGeometryLimits.maxSpringResponse, prefix + "Preview transition speed")
        }
        func spacing(_ value: Double, _ what: String) throws {
            try require(value >= 0 && value <= maxSpacing, "\(what) must be between 0 and \(Int(maxSpacing)) (found \(value)).")
        }
        func fraction(_ value: Double, _ what: String) throws {
            try require(value >= 0 && value <= 1, "\(what) must be between 0 and 1 (found \(value)).")
        }

        try require(
            (1...currentSchemaVersion).contains(s.schemaVersion),
            "This settings file was saved by a newer or unsupported version of Tessera."
        )
        try require(
            s.ring.wedges.count == 8,
            "The ring needs exactly 8 directions (found \(s.ring.wedges.count))."
        )

        let c = s.sizing
        try require(
            c.minColumnWidth > 0 && c.minColumnWidth <= c.idealColumnWidth && c.idealColumnWidth <= c.maxColumnWidth,
            "Column widths must be positive, with minimum no larger than ideal and ideal no larger than maximum."
        )
        try require(c.maxColumnWidth <= SettingsGeometryLimits.maxColumnWidth &&
                    c.minRowHeight > 0 && c.minRowHeight <= SettingsGeometryLimits.maxRowHeight,
                    "Column widths and the row height must be within the supported point limits.")
        try require(
            (1...maxColumns).contains(c.maxColumns),
            "Maximum columns must be between 1 and \(maxColumns) (found \(c.maxColumns))."
        )

        try spacing(s.defaultGap, "The default gap")
        try spacing(s.defaultPadding, "The default padding")

        let r = s.ring
        try require(
            r.deadZone >= 0 && r.deadZone < r.flickDistance,
            "The ring’s centre cancel area must be smaller than the point threshold."
        )
        try require(r.topBand >= 0 && r.bottomBand >= 0 && r.topBand + r.bottomBand < 1,
                    "Top and bottom bands must each be at least 0 and add up to less than 100%.")
        try bounded(r.radius, SettingsGeometryLimits.ringRadius, "Ring radius")
        try bounded(r.thickness, SettingsGeometryLimits.ringThickness, "Ring thickness")
        try bounded(r.flickDistance, 0...SettingsGeometryLimits.maxPointThreshold, "Point threshold")
        try require(directionsReachable(r), "The point threshold must be outside the ring, or no direction can be picked.")

        try require(r.pointingHintsSeen.map { $0 >= 0 } ?? true, "The pointing hint count can’t be negative.")

        try preview(s.preview)

        try require(s.hudSeconds >= 0.3 && s.hudSeconds <= 10, "Messages must stay between 0.3 and 10 seconds.")

        try require(
            s.snapDuration >= 0 && s.snapDuration <= SnapSpeed.maxSeconds,
            "Snap duration must be between 0 and \(SnapSpeed.maxSeconds) seconds."
        )
        try bounded(s.splitNewWindowWait, 0...TesseraSettings.maxNewWindowWait, "The wait before tiling a new app")
        try bounded(s.dragSnap.sharedEdgePause, DragSnapSettings.pauseRange, "The pause at shared edges")

        // Only corrupt numbers and the cap are rejected. A split whose slots don't match its key, or whose
        // slots overlap, is harmless: at Tile time the applier returns nil when the apps don't match (Tile
        // then uses equal shares) and lays overlapping slots out as learned. Rejecting either here would
        // quarantine the user's whole settings file.
        try require(s.learnedSplits.count <= SplitMemory.capacity,
                    "Too many learned splits (at most \(SplitMemory.capacity)).")
        for split in s.learnedSplits {
            for r in split.slots.map(\.rect) {
                try require(isUsable(r), "A learned split has an invalid size.")
            }
        }

        try validateLayouts(s.namedLayouts)

        for (key, layout) in s.soloLayouts ?? [:] {
            try require(SoloLayout.isValidKey(key), "A single-window layout needs a stable display identifier.")
            try require(layout.custom?.isValidSoloRect != false, "A custom single-window frame is invalid.")
            try require(layout.apps.count <= SoloLayout.capacity,
                        "Too many saved single-window apps (at most \(SoloLayout.capacity)).")
            try require(layout.apps.allSatisfy { SoloLayout.isValidKey($0.key) && $0.value.isValidSoloRect },
                        "A saved single-window app or frame is invalid.")
            try require(layout.keepApps.count <= SoloLayout.capacity,
                        "Too many single-window exceptions (at most \(SoloLayout.capacity)).")
            try require(layout.keepApps.allSatisfy(SoloLayout.isValidKey),
                        "A single-window exception needs an app identifier.")
        }

        for key in s.displayOverrides.keys.sorted() {
            let profile = s.displayOverrides[key] ?? DisplayProfile(columns: 0)
            try require((1...maxColumns).contains(profile.columns),
                        "A saved display profile needs 1 to \(maxColumns) columns (found \(profile.columns)).")
            try spacing(profile.gap, "A saved display profile’s gap")
            try spacing(profile.padding, "A saved display profile’s padding")
            if let group = profile.groupLayout {
                try bounded(group.minimumTileWidth, GroupLayoutSettings.tileWidthRange, "A saved display profile’s minimum tile width")
                try bounded(group.minimumTileHeight, GroupLayoutSettings.tileHeightRange, "A saved display profile’s minimum tile height")
                try bounded(group.maximumColumns, GroupLayoutSettings.columnsRange, "A saved display profile’s maximum group columns")
                try bounded(group.maximumRows, GroupLayoutSettings.rowsRange, "A saved display profile’s maximum group rows")
            }
        }

        let builtInThemeNames = Set(Theme.builtIn.map(\.name))
        var seenThemeNames = Set<String>()
        for theme in s.customThemes {
            try require(!theme.name.isEmpty, "Every custom theme needs a name.")
            try require(!builtInThemeNames.contains(theme.name), "Custom theme “\(theme.name)” can’t reuse a built-in theme name.")
            try require(seenThemeNames.insert(theme.name).inserted, "Each custom theme needs a unique name.")
            try fraction(theme.ring.opacity, "Theme “\(theme.name)” ring opacity")
            for (label, hex) in [
                ("ring colour", theme.ring.fillHex), ("lines and icons colour", theme.ring.strokeHex),
                ("grid colour", theme.ring.gridHex), ("selected layout colour", theme.accentHex),
                ("snap preview colour", theme.previewHex), ("label colour", theme.labelHex),
                ("label text colour", theme.labelTextHex), ("current frame outline colour", theme.outlineHex),
                ("dimming colour", theme.dimHex),
            ] {
                try require(isValidHex(hex), "Theme “\(theme.name)” has an invalid \(label).")
            }
            try preview(theme.preview, prefix: "Theme “\(theme.name)” ")
        }

        let ids = s.hotkeys.map(\.id)
        try require(ids.allSatisfy { !$0.isEmpty }, "Every shortcut needs an identifier.")
        try require(Set(ids).count == ids.count, "Two shortcuts share the same identifier; each needs its own.")
        for binding in s.hotkeys {
            try require(!isDisallowedHotkeyCommand(binding.command), "A shortcut can’t run an internal Tessera action.")
            if case let .apply(target, _) = binding.command {
                try require(isValidTarget(target), "A shortcut has an invalid column range.")
            }
        }

        try require(s.cycles.allSatisfy { !$0.name.isEmpty }, "Every cycle needs a name.")
        try require(Set(s.cycles.map(\.name)).count == s.cycles.count, "Each cycle needs a unique name.")
        for cycle in s.cycles {
            try require(cycle.steps.allSatisfy(isValidTarget), "Cycle “\(cycle.name)” has an invalid column range.")
        }
        try require(!s.trigger.keyCodes.isEmpty, "The trigger chord needs at least one key.")
        try require(s.trigger.keyCodes.isSubset(of: triggerModifierKeys), "The trigger can only use modifier keys.")
    }

    // These are the device key codes the native input tap reports (Control, Option, Command, Shift and Fn).
    static let triggerModifierKeys: Set<UInt16> = [54, 55, 56, 58, 59, 60, 61, 62, 63]

    static func isValidHex(_ value: String) -> Bool {
        var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") { trimmed.removeFirst() }
        guard trimmed.count == 6 || trimmed.count == 8 else { return false }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            (48...57).contains(scalar.value) || (65...70).contains(scalar.value) || (97...102).contains(scalar.value)
        }
    }

    static func isValidTarget(_ target: Target) -> Bool {
        switch target {
        case .action: true
        case let .span(columns, _):
            columns.lowerBound != 0 && columns.upperBound != 0
                && (columns.lowerBound > 0) == (columns.upperBound > 0)
        }
    }

    static func isDisallowedHotkeyCommand(_ command: Command) -> Bool {
        switch command {
        case .finishDrag, .soloWindow, .undoAndSkipAutoTile, .saveLayout: true
        default: false
        }
    }

    /// With pointing on, a move past `flickDistance` points at the grid, so the wedges live between the cancel
    /// area and that distance. The drawn ring must fit inside it (the Ring pane's sliders keep it so).
    static func directionsReachable(_ r: RingSettings) -> Bool {
        !r.pointing || (r.outerRadius <= r.flickDistance && r.cancelRadius < r.flickDistance)
    }

    /// A learned slot inside the unit square, with float rounding at the far edge tolerated.
    static func isUsable(_ r: UnitRect) -> Bool {
        r.x.isFinite && r.y.isFinite && r.width.isFinite && r.height.isFinite
            && r.width > 0 && r.height > 0 && r.x >= 0 && r.y >= 0
            && r.x + r.width <= 1.0001 && r.y + r.height <= 1.0001
    }
}
