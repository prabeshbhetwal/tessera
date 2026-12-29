import CoreGraphics

/// Which display a command acts on (M2 spec §2).
public enum DisplaySelector: Codable, Equatable, Hashable, Sendable {
    /// Display containing the frontmost window's centre.
    case current
    case cursor
    /// 1-based, displays sorted by frame.minX then frame.minY.
    case index(Int)
    /// `DisplayID.storageKey`.
    case id(String)
}

public enum DisplayStep: Codable, Equatable, Sendable {
    case next, previous
    case index(Int)
}

public enum ColumnChange: Codable, Equatable, Sendable {
    case set(Int)
    case delta(Int)

    /// Automation accepts any Int; clamp overflow before it can trap the app.
    public func resolved(from current: Int, within range: ClosedRange<Int>) -> Int {
        let wanted: Int
        switch self {
        case .set(let value): wanted = value
        case .delta(let value):
            let (sum, overflow) = current.addingReportingOverflow(value)
            wanted = overflow ? (value > 0 ? range.upperBound : range.lowerBound) : sum
        }
        return min(max(wanted, range.lowerBound), range.upperBound)
    }
}

/// Where a window should go. Span columns are 1-based; negatives count from the right (-1 = last).
public enum Target: Codable, Equatable, Sendable {
    case action(WindowAction)
    case span(columns: ClosedRange<Int>, band: Band)
}

/// Context-bound menu actions. The executor verifies the live window again before applying them.
public enum SoloAction: String, Codable, Equatable, Sendable {
    case undo, centreThird, remember, useForDisplay, keep, forget
}

/// The single command language every input surface produces.
public enum Command: Codable, Equatable, Sendable {
    case apply(Target, display: DisplaySelector)
    case cycle(name: String)
    case columns(ColumnChange, display: DisplaySelector)
    case moveToDisplay(DisplayStep)
    /// Tile eligible windows on the display. Use its learned split for those apps or equal shares.
    case tileWindows(display: DisplaySelector)
    /// Like `tileWindows`, but always in equal shares. Any learned split is kept for the next Tile, and adjusting
    /// the windows afterwards does not teach a new one.
    case tileEvenly(display: DisplaySelector)
    /// Saves how the windows on the display are arranged now, so Tile reuses it.
    case rememberSplit(display: DisplaySelector)
    /// Forgets the learned split for the display's current apps, so Tile returns to equal shares.
    case forgetSplit(display: DisplaySelector)
    /// Moves the open windows of a named layout to their saved places.
    case applyLayout(name: String)
    /// Saves the current arrangement as a new layout, or with `replacing` over the one with this name.
    case saveLayout(name: String, replacing: Bool)
    /// Puts windows back where they last settled on the connected displays. Only a person can ask for it.
    case restoreDesk
    /// Opens the help coach on request.
    case explain
    case undo
    /// Does again what the last Undo took back.
    case redo
    case soloWindow(SoloAction, token: String)
    /// Carries out what a window dragged by hand was let go on. The token is good once, for the drag Tessera made it for.
    case finishDrag(token: String)
    /// Undoes the last automatic tile, rolls back any learned split from it, and excludes `bundleID` from auto-tiling.
    case undoAndSkipAutoTile(bundleID: String, appName: String?, expectedMarker: Int?)
    case openSettings
    case listDisplays
    case describeWindow
    case exportSettings(path: String)
    case importSettings(path: String)

    /// Its failure can hold a layout's name, which is the person's own words, or say which apps were open on their desk.
    public var hasPrivateFailure: Bool {
        switch self {
        case .applyLayout, .saveLayout, .restoreDesk: true
        default: false
        }
    }
}

public struct DisplayInfo: Codable, Equatable, Sendable {
    public let index: Int
    public let id: String
    public let name: String?
    public let frame: CGRect
    public let columns: Int
    public let minColumns: Int
    public let maxColumns: Int

    public var isPortrait: Bool { frame.height > frame.width }

    /// Orientation- and singular-aware count label ("1 column", "4 columns", "3 rows").
    public var columnCountDescription: String {
        let unit = isPortrait ? (columns == 1 ? "row" : "rows") : (columns == 1 ? "column" : "columns")
        return "\(columns) \(unit)"
    }

    public init(index: Int, id: String, name: String?, frame: CGRect, columns: Int, minColumns: Int, maxColumns: Int) {
        self.index = index
        self.id = id
        self.name = name
        self.frame = frame
        self.columns = columns
        self.minColumns = minColumns
        self.maxColumns = maxColumns
    }
}

public struct WindowInfo: Codable, Equatable, Sendable {
    public let app: String?
    public let bundleID: String?
    public let frame: CGRect
    public let displayIndex: Int?

    /// The integer-point frame used by the Describe Window Shortcut.
    public var frameDescription: String? {
        guard frame.size.width > 0, frame.size.height > 0,
              let width = Int(exactly: frame.width.rounded(.towardZero)),
              let height = Int(exactly: frame.height.rounded(.towardZero)),
              let x = Int(exactly: frame.minX.rounded(.towardZero)),
              let y = Int(exactly: frame.minY.rounded(.towardZero)) else { return nil }
        return "\(width)×\(height) at \(x), \(y)"
    }

    public init(app: String?, bundleID: String?, frame: CGRect, displayIndex: Int?) {
        self.app = app
        self.bundleID = bundleID
        self.frame = frame
        self.displayIndex = displayIndex
    }
}

/// Result returned to every surface. Queries fill `displays` / `window`.
public struct CommandResult: Codable, Equatable, Sendable {
    public let ok: Bool
    public let message: String?
    public let displays: [DisplayInfo]?
    public let window: WindowInfo?
    /// Set when the reason has a code of its own, such as `timeoutErrorCode`.
    public let errorCode: String?
    /// True when a newer command took the window over, so this one changed nothing that lasted (`ok` is false).
    public let superseded: Bool?

    public init(ok: Bool, message: String? = nil, displays: [DisplayInfo]? = nil, window: WindowInfo? = nil,
                errorCode: String? = nil, superseded: Bool? = nil) {
        self.ok = ok
        self.message = message
        self.displays = displays
        self.window = window
        self.errorCode = errorCode
        self.superseded = superseded
    }

    public static func failure(_ message: String) -> CommandResult { CommandResult(ok: false, message: message) }
    public static let timeoutErrorCode = "timeout"
    public static func timeout(_ message: String) -> CommandResult {
        CommandResult(ok: false, message: message, errorCode: timeoutErrorCode)
    }
    public static let success = CommandResult(ok: true)
}
