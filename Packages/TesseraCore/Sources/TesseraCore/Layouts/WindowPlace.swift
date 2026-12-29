import CoreGraphics
import Foundation

/// Where one window was: its app, its display and its share of that display's usable area. It holds no window title,
/// because titles name documents, people and web pages, and settings can be exported.
public struct WindowPlace: Codable, Equatable, Sendable {
    public var bundleID: String
    /// `DisplayID.storageKey`.
    public var display: String
    /// Fractions of the usable area with the gap taken out (see `area(of:)`), so a place survives a change of
    /// resolution, Dock, padding or gap.
    public var rect: UnitRect

    public init(bundleID: String, display: String, rect: UnitRect) {
        self.bundleID = bundleID
        self.display = display
        self.rect = rect
    }

    /// `nil` when the place could not be found again: a display without a stable identity, or a frame with no size.
    /// `frame` is in AppKit coordinates.
    public init?(bundleID: String, frame: CGRect, on display: DisplayContext) {
        let half = display.profile.gap / 2
        let rect = UnitRect(frame.insetBy(dx: -half, dy: -half), in: Self.area(of: display))
        guard !bundleID.isEmpty, !display.id.hasTransientStorageKey else { return nil }
        self.init(bundleID: bundleID, display: display.id.storageKey, rect: rect)
        guard frame.width > 0, frame.height > 0, isUsable else { return nil }
    }

    /// The frame this place means on `display` now, in AppKit coordinates. A window that would have no title bar left
    /// to drag comes back inside the visible area.
    public func frame(on display: DisplayContext) -> CGRect {
        let half = display.profile.gap / 2
        let whole = rect.absolute(in: Self.area(of: display))
        let inset = whole.insetBy(dx: min(half, whole.width / 4), dy: min(half, whole.height / 4))
        // `WindowRecovery` measures the title bar from the top left.
        return Self.flipped(WindowRecovery.frame(Self.flipped(inset), displays: [Self.flipped(display.visibleFrame)]))
    }

    /// Within a pixel or two, or the rounding an app applies to its own frame, the window is where it belongs.
    public static func matches(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.maxX - b.maxX) <= tolerance && abs(a.maxY - b.maxY) <= tolerance
    }

    static let tolerance: CGFloat = 4

    /// Half a gap wider than the usable area on every side. A window has half a gap taken off each edge, so adjoining
    /// windows share an edge here and the fractions no longer depend on the gap.
    private static func area(of display: DisplayContext) -> CGRect {
        let half = display.profile.gap / 2
        return GridGeometry.usableFrame(display.visibleFrame, profile: display.profile).insetBy(dx: -half, dy: -half)
    }

    private static func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: -rect.maxY, width: rect.width, height: rect.height)
    }

    /// A window can hang off a display's edge, so a fraction may be a little outside 0 to 1. Anything further is damage.
    var isUsable: Bool {
        let range = -4.0...4.0
        return !bundleID.isEmpty && !display.isEmpty && range.contains(rect.x) && range.contains(rect.y)
            && rect.width > 0 && rect.width <= 4 && rect.height > 0 && rect.height <= 4
    }
}

/// A window on screen now, as the layout rules see it. Coordinates are AppKit's.
public struct OpenWindow: Equatable, Sendable {
    public typealias Identity = HelpEvent.WindowIdentity
    public let bundleID: String
    public let identity: Identity?
    public let frame: CGRect

    public init(bundleID: String, identity: Identity?, frame: CGRect) {
        self.bundleID = bundleID
        self.identity = identity
        self.frame = frame
    }
}
