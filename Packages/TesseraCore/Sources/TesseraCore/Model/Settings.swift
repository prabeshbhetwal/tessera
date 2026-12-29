/// Modifier keycodes held together to open the ring. Default: Left Control + Left Option + Left Command.
public struct TriggerChord: Codable, Equatable, Sendable {
    public var keyCodes: Set<UInt16>

    public init(keyCodes: Set<UInt16>) { self.keyCodes = keyCodes }
    public static let `default` = TriggerChord(keyCodes: [59, 58, 55])
}

public struct RingSettings: Codable, Equatable, Sendable {
    /// No longer drives selection (the ring's empty middle is the cancel area, see `cancelRadius`).
    /// Kept so settings files keep their shape and validation.
    public var deadZone: Double = 10
    public var flickDistance: Double = 90
    /// 8 wedges, first centred straight up, clockwise.
    public var wedges: [WindowAction] = [
        .maximize, .topRightQuarter, .rightHalf, .bottomRightQuarter,
        .center, .bottomLeftQuarter, .leftHalf, .topLeftQuarter,
    ]
    public var radius: Double = 50
    public var thickness: Double = 22
    public var topBand: Double = 0.30
    public var bottomBand: Double = 0.30
    // Optional so files written before they existed still decode; read and write the computed twins.
    public var boundary: Bool?
    public var columnNumbers: Bool?
    public var pointingHint: Bool?
    /// Pointing sessions that have shown the hint so far; nil = none.
    public var pointingHintsSeen: Int?
    /// Optional for compatibility with exports made before Ring selection motion was configurable.
    public var selectionMotion: Bool?
    public var selectionMotionEnabled: Bool {
        get { selectionMotion ?? true }
        set { selectionMotion = newValue }
    }

    /// Whether the next pointing session should carry the hint.
    public var pointingHintDue: Bool {
        showPointingHint && (pointingHintsSeen ?? 0) < PreviewModel.hintSessions
    }

    /// Circle on screen at `flickDistance`, where pointing starts. Off by default.
    public var showBoundary: Bool {
        get { boundary ?? false }
        set { boundary = newValue }
    }

    /// 1 2 3 … over the grid's columns while pointing.
    public var showColumnNumbers: Bool {
        get { columnNumbers ?? true }
        set { columnNumbers = newValue }
    }

    /// "Col 2 · click to add columns" for the first `PreviewModel.hintSessions` pointing sessions.
    public var showPointingHint: Bool {
        get { pointingHint ?? true }
        set { pointingHint = newValue }
    }

    /// The ring's empty middle: nothing is selected inside it, so releasing there cancels.
    public var cancelRadius: Double { max(radius - thickness / 2, 8) }
    /// Outer edge of the drawn ring.
    public var outerRadius: Double { radius + thickness / 2 }

    // Appearance. Hiding the ring keeps every gesture working; only the drawing goes.
    public var showRing = true
    /// Plain-language selection and input guidance beside the direction dial.
    public var showActionLabels = true
    /// The small picture inside each wedge. Always drawn: without it the ring is a blank donut.
    public var iconStyle: RingIconStyle = .layouts
    /// The vibrant blur behind the wedges.
    public var frosted = true
    /// Column outlines and band lines while pointing.
    public var showGrid = true

    // Gestures.
    /// A short move picks a wedge. Off: any move past the dead zone points at the grid.
    public var directions = true
    /// Slow movement or a pause beyond the point threshold selects a column.
    public var pointing = true
    public var clickToSpan = true
    public var scrollChangesColumns = true
    /// Pressing and releasing the trigger without moving runs Tile on that display.
    public var tapTilesWindows = false

    public init() {}
    public static let `default` = RingSettings()
}

/// What fills the snap preview box.
public enum PreviewStyle: String, Codable, CaseIterable, Sendable {
    /// Accent-tinted box. Instant, needs no permission.
    case tint
    /// Tinted box, then the window's snapshot fades in (needs Screen Recording; stays tinted without it).
    case snapshot
    /// Tinted box with the app's icon in the middle.
    case appIcon

    public var displayName: String {
        switch self {
        case .tint: "Tinted box"
        case .snapshot: "Window snapshot"
        case .appIcon: "App icon"
        }
    }
}

/// What each wedge shows: a picture of its layout, or an arrow pointing its way.
public enum RingIconStyle: String, Codable, CaseIterable, Sendable {
    case layouts, arrows
}

/// The menu bar item's picture: one of Tessera's own glyphs, drawn by the app.
public enum MenuBarIcon: String, Codable, CaseIterable, Sendable {
    case tiles, badge, slot, mosaic, ring, split, columns, quarters

    public var displayName: String { rawValue.capitalized }

    /// Files from before the glyphs stored SF Symbol names; each loads as its nearest glyph. An unknown name loads as
    /// Tiles rather than failing, since one stale picture must never set the whole settings file aside.
    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? Self.symbolNames[raw] ?? .tiles
    }

    static let symbolNames: [String: MenuBarIcon] = [
        "square.grid.3x2": .tiles, "rectangle.split.3x1": .columns, "rectangle.split.2x1": .split,
        "square.grid.2x2": .quarters, "macwindow": .badge, "circle.dashed": .ring,
    ]
}

/// Where the short messages appear on the screen under the mouse.
public enum HUDPosition: String, Codable, CaseIterable, Sendable {
    case top, center, bottom

    public var displayName: String {
        switch self {
        case .top: "Top"
        case .center: "Centre"
        case .bottom: "Bottom"
        }
    }
}

public enum AppearanceMode: String, Codable, CaseIterable, Sendable {
    case system, light, dark

    public var displayName: String {
        switch self {
        case .system: "Match System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

public enum LabelPosition: String, Codable, Sendable {
    case center, bottom
}

public struct PreviewSettings: Codable, Equatable, Sendable {
    // Optional so files written before they existed still decode (an old `showThumbnail` key is
    // ignored, so everyone starts on the tinted box); read and write the computed twins.
    public var previewStyle: PreviewStyle?
    public var outlineCurrent: Bool?
    public var outlineNeighbourGoals: Bool?

    public var style: PreviewStyle {
        get { previewStyle ?? .tint }
        set { previewStyle = newValue }
    }

    /// Dashed outline of the window's current frame. On until switched off.
    public var showCurrentOutline: Bool {
        get { outlineCurrent ?? true }
        set { outlineCurrent = newValue }
    }

    /// Outline of where each neighbour that makes room ends up. On until switched off.
    public var showNeighbourGoals: Bool {
        get { outlineNeighbourGoals ?? true }
        set { outlineNeighbourGoals = newValue }
    }

    public var showLabel = true
    /// What the label says: "1280 × 1047" and "cols 2–3 · top". Both off hides it.
    public var labelShowsSize = true
    public var labelShowsSlot = true
    /// Dim the windows the preview covers.
    public var showNeighbours = true
    /// The preview glides between selections. Off by default: a jump tracks the cursor with no delay.
    public var morph = false
    public var opacity: Double = 0.35
    public var borderWidth: Double = 2
    public var cornerRadius: Double = 10
    public var useWindowCornerRadius = false
    public var labelPosition: LabelPosition = .center
    public var dimStrength: Double = 0.35
    /// Spring response in seconds, 0...0.4. 0 disables the morph.
    public var springResponse: Double = 0.1

    public init() {}
    public static let `default` = PreviewSettings()
}

public struct RingStyle: Codable, Equatable, Sendable {
    public var fillHex: String
    public var strokeHex: String
    public var opacity: Double
    /// Column outlines and band lines while pointing.
    public var gridHex: String

    public init(fillHex: String, strokeHex: String, opacity: Double, gridHex: String = "#FFFFFF") {
        self.fillHex = fillHex
        self.strokeHex = strokeHex
        self.opacity = opacity
        self.gridHex = gridHex
    }
}

/// Single versioned settings model (spec §6.4).
public struct TesseraSettings: Codable, Equatable, Sendable {
    public var schemaVersion = 2
    public var trigger: TriggerChord = .default
    public var sizing: SizingConstants = .default
    public var defaultGap: Double = 8
    public var defaultPadding: Double = 8
    /// Keyed by `DisplayID.storageKey`.
    public var displayOverrides: [String: DisplayProfile] = [:]
    public var ring: RingSettings = .default
    public var preview: PreviewSettings = .default
    public var themeName = "Default"
    public var customThemes: [Theme] = []
    public var excludedBundleIDs: [String] = []
    /// Apps skipped by automatic tiling, group splits and rebalancing; manual Ring/shortcut snaps still work.
    public var autoTileExcludedBundleIDs: [String] = []
    public var launchAtLogin = false
    /// Older settings files omit the preference and open Settings as a floating window.
    public var settingsWindowOnTop: Bool?
    public var keepsSettingsOnTop: Bool {
        get { settingsWindowOnTop ?? true }
        set { settingsWindowOnTop = newValue }
    }
    public var showMenuBarIcon = true
    // M2 (schema v2): keyboard + automation.
    public var hotkeys: [HotkeyBinding] = HotkeyBinding.defaults
    public var cycles: [Cycle] = Cycle.defaults
    public var ringKeyNavigation = true
    public var announceSelection = true
    /// Master switch for every global hotkey; each binding keeps its own switch too.
    public var hotkeysEnabled = true
    public var showsMenuShortcuts: Bool { hotkeysEnabled && menuBarItems.shortcutKeys }
    /// Short messages near the bottom of the screen ("5 columns", "No window to move").
    public var showHUD = true
    public var hudPosition: HUDPosition = .bottom
    /// Seconds a message stays before it fades.
    public var hudSeconds = 1.2
    public var menuBarIcon: MenuBarIcon = .tiles
    public var menuBarItems = MenuBarItems()
    /// Light or dark for Tessera's own windows (Settings, setup); `.system` follows macOS.
    public var appearance: AppearanceMode = .system
    /// Settings search also asks Apple's on-device model what a search written as a sentence means. Off until the
    /// person turns it on; a file without the key loads it off, and a stored value is kept either way.
    public var searchUsesAppleIntelligence = false
    /// Seconds a snapped window takes to glide to its new frame; 0 jumps straight there.
    /// Read and write it through `snapSeconds`, which clamps.
    public var snapDuration: Double = 0

    /// Include fully covered windows when Tile All Windows or Tile Evenly is invoked.
    public var tileIncludesCoveredWindows = true
    /// Remember how windows were arranged by hand and reapply it the next time the same apps are tiled.
    public var learnSplits = true
    /// Put each app back in the slot it had, rather than keep the current window order with the learned sizes.
    public var splitRestoresOrder = false
    public var splitGapPlacement: SplitGapPlacement = .staysInPlace
    public var splitGapWhenGrowing: SplitGapWhenGrowing = .fixed
    /// After a Tile, resizing or moving one window makes the windows beside it follow its edges, so nothing is left
    /// uncovered or stacked. Needs `learnSplits`, whose watch notices the change.
    public var splitReflowsNeighbours = true
    /// Rebalance neighbouring windows when snapping with the Ring or shortcuts. Needs `learnSplits`.
    public var splitRebalancesOnSnap = true
    /// Whether snap rebalancing acts only on displays already tiled, or on every display.
    public var splitSnapRebalanceScope: SplitSnapRebalanceScope = .tiledDisplays
    /// Automatically update remembered splits after a balanced Ring or shortcut snap. Needs `splitRebalancesOnSnap`.
    public var splitLearnsFromSnaps = true
    /// When a tiled window closes, the remaining apps use their saved split or sizes before a neighbour fills the gap.
    /// Needs `learnSplits`.
    public var splitFillsClosedGap = true
    /// When one window of a stacked corner column closes, expand its stacked partner in place or restore a saved split.
    public var splitCornerCloseAction: SplitCornerCloseAction = .expandPartner
    /// What the rest of a side-by-side group does when one of its windows is minimised (see `minimiseFillsGap`).
    public var splitOnMinimise: SplitMinimiseAction = .retile
    /// What the rest of a side-by-side group does when a window closes but its app keeps running in the Dock (Wispr
    /// Flow, Slack, Mail): cover its space, or leave it for the window to come back to. Needs `splitFillsClosedGap`.
    public var splitOnCloseKeepsRunning: SplitMinimiseAction = .retile
    /// When a new window opens beside a side-by-side group, the group is tiled again with it: the learned split for
    /// the apps now there when there is one, otherwise equal shares. Needs `learnSplits`.
    public var splitTilesNewWindow = true
    /// Which displays `splitTilesNewWindow` acts on. A file holding the oldest value moves to the default once
    /// (`SplitNewWindowScope.init(from:)`).
    public var splitNewWindowScope: SplitNewWindowScope = .everyDisplay
    /// Seconds a new window must stay open before `splitTilesNewWindow` tiles it in equal shares, when the apps now
    /// beside it have no learned split, so a window opened for a moment (Wispr Flow, Finder) is left alone. A learned
    /// split applies at once. 0 tiles right away. Read it through `splitNewWindowWaitSeconds`, which clamps.
    public var splitNewWindowWait = 0
    /// What happens when an automatic single-row join hits app minimum widths and cannot fit on the display.
    public var splitJoinOverflowAction: SplitJoinOverflowAction = .keepIntact
    /// When a group tile cannot fit and rolls back, snap windows back immediately instead of gliding at `snapDuration`.
    public var splitInstantRollback = false
    /// Dropping a dragged tiled window on another in its group makes the two trade places.
    public var dragSwapsWindows = true
    public var dragSnap = DragSnapSettings()
    /// Oldest first, at most `SplitMemory.capacity`.
    public var learnedSplits: [LearnedSplit] = []
    /// Single-window preferences by stable `DisplayID.storageKey`, independent of profiles and learned splits.
    public var soloLayouts: [String: SoloLayout]?
    /// Window arrangements saved by name, in the order they were made.
    public var namedLayouts: [NamedLayout] = []
    /// Remember where windows settle on each set of displays, for Restore My Desk. What is remembered is never here:
    /// it stays in its own file on this Mac (`DeskMemory`).
    public var remembersDesk = true
    public var updates = UpdateSettings()
    public var help = HelpSettings()

    public init() {}
    public static let defaults = TesseraSettings()

    /// Minimising a window of a side-by-side group counts as closing it: the rest cover its space
    /// (`splitFillsClosedGap`), and restoring it tiles it back in as a newly opened window (`splitTilesNewWindow`).
    /// Otherwise nothing moves and the space waits for it.
    public var minimiseFillsGap: Bool { learnSplits && splitFillsClosedGap && splitOnMinimise == .retile }

    /// Every bundle identifier skipped by automatic tiling, rebalancing and group splits.
    public var tilingExcludedBundleIDs: Set<String> { Set(excludedBundleIDs).union(autoTileExcludedBundleIDs) }
}
