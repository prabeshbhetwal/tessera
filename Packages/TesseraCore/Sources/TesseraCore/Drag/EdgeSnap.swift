import CoreGraphics

/// What macOS itself does with a window dragged to a screen edge (System Settings › Desktop & Dock › Windows). Tessera
/// leaves those places alone, so one drag is never acted on twice.
public struct SystemTiling: Equatable, Sendable {
    /// "Drag windows to left or right edge of screen to tile", which covers the corners too.
    public var sides: Bool
    /// "Drag windows to menu bar to fill screen".
    public var top: Bool
    /// "Hold ⌥ key while dragging windows to tile", which works anywhere on the screen.
    public var option: Bool

    public init(sides: Bool = false, top: Bool = false, option: Bool = false) {
        self.sides = sides
        self.top = top
        self.option = option
    }

    public static let off = SystemTiling()
}

/// Where a window dragged to an edge or corner goes.
public struct EdgeSnapTarget: Equatable, Sendable {
    public let action: WindowAction
    /// `DisplayID.storageKey`.
    public let display: String
    /// Another display begins just past the edge, so the pointer has to rest here first (see `EdgeRest`).
    public let isShared: Bool

    public init(action: WindowAction, display: String, isShared: Bool) {
        self.action = action
        self.display = display
        self.isShared = isShared
    }
}

/// Which edge or corner of a display a point is at. AppKit global coordinates throughout.
public enum EdgeSnap {
    private enum Side { case left, right, top, bottom }

    /// The pointer stops at an outer edge, so only its last few points count.
    static let reach: CGFloat = 4
    /// Nothing stops it at an edge two displays share, so resting there has to be possible.
    static let sharedReach: CGFloat = 12

    /// Nil away from the edges, where the matching option is off, and where macOS acts instead.
    public static func target(at point: CGPoint, on displays: [DisplayContext], settings: DragSnapSettings,
                              system: SystemTiling = .off) -> EdgeSnapTarget? {
        guard settings.enabled, let display = displays.display(at: point), !systemActs(at: point, on: displays, system: system) else { return nil }
        func shared(_ side: Side) -> Bool { isShared(side, at: point, of: display, among: displays) }
        func isNear(_ side: Side) -> Bool { distance(point, to: side, of: display.frame) <= (shared(side) ? sharedReach : reach) }
        func target(_ action: WindowAction, _ sides: Side...) -> EdgeSnapTarget {
            EdgeSnapTarget(action: action, display: display.id.storageKey, isShared: sides.contains(where: shared))
        }
        let across: Side? = isNear(.left) ? .left : isNear(.right) ? .right : nil
        if settings.corners, let (side, end) = corner(point, of: display.frame, isNear: isNear) {
            switch (side, end) {
            case (.left, .top): return target(.topLeftQuarter, side, end)
            case (.left, _): return target(.bottomLeftQuarter, side, end)
            case (_, .top): return target(.topRightQuarter, side, end)
            default: return target(.bottomRightQuarter, side, end)
            }
        }
        if let across { return settings.sides ? target(across == .left ? .leftHalf : .rightHalf, across) : nil }
        return isNear(.top) && settings.top ? target(.maximize, .top) : nil
    }

    /// Whether macOS would tile a window let go here.
    public static func systemActs(at point: CGPoint, on displays: [DisplayContext], system: SystemTiling) -> Bool {
        guard system.sides || system.top, let display = displays.display(at: point) else { return false }
        let menuBar = max(sharedReach, display.frame.maxY - display.visibleFrame.maxY)
        if system.top, distance(point, to: .top, of: display.frame) <= menuBar { return true }
        guard system.sides else { return false }
        let isNear = { (side: Side) in distance(point, to: side, of: display.frame) <= sharedReach }
        return isNear(.left) || isNear(.right) || corner(point, of: display.frame, isNear: isNear) != nil
    }

    /// The two edges of the corner `point` is in: at one of them, and not far along it from the other.
    private static func corner(_ point: CGPoint, of frame: CGRect, isNear: (Side) -> Bool) -> (side: Side, end: Side)? {
        let length = min(160, min(frame.width, frame.height) / 6)
        func isWithin(_ side: Side) -> Bool { distance(point, to: side, of: frame) <= length }
        guard let side: Side = isWithin(.left) ? .left : isWithin(.right) ? .right : nil,
              let end: Side = isWithin(.top) ? .top : isWithin(.bottom) ? .bottom : nil,
              isNear(side) || isNear(end) else { return nil }
        return (side, end)
    }

    private static func distance(_ point: CGPoint, to side: Side, of frame: CGRect) -> CGFloat {
        switch side {
        case .left: point.x - frame.minX
        case .right: frame.maxX - point.x
        case .top: frame.maxY - point.y
        case .bottom: point.y - frame.minY
        }
    }

    private static func isShared(_ side: Side, at point: CGPoint, of display: DisplayContext, among displays: [DisplayContext]) -> Bool {
        let frame = display.frame
        // Displays lined up by hand can sit a point or two apart.
        let past = switch side {
        case .left: CGPoint(x: frame.minX - 3, y: point.y)
        case .right: CGPoint(x: frame.maxX + 3, y: point.y)
        case .top: CGPoint(x: point.x, y: frame.maxY + 3)
        case .bottom: CGPoint(x: point.x, y: frame.minY - 3)
        }
        return displays.contains { $0.id != display.id && $0.frame.insetBy(dx: -1, dy: -1).contains(past) }
    }
}

/// Holds a target at a shared edge back until the pointer has rested there, so crossing to the next display never snaps.
struct EdgeRest {
    /// How far the pointer may drift and still be resting.
    static let drift: CGFloat = 10

    private var waiting: (target: EdgeSnapTarget, anchor: CGPoint, since: Double)?
    private var hasRested = false

    /// When the target being waited for may act, if the pointer stays.
    private(set) var readyAt: Double?

    mutating func reset() {
        waiting = nil
        hasRested = false
        readyAt = nil
    }

    mutating func allows(_ target: EdgeSnapTarget?, at point: CGPoint, time: Double, pause: Double) -> Bool {
        guard let target, target.isShared else {
            waiting = nil
            hasRested = false
            readyAt = nil
            return target != nil
        }
        if let waiting, waiting.target == target {
            if hasRested { return true }
            if hypot(point.x - waiting.anchor.x, point.y - waiting.anchor.y) <= Self.drift {
                guard time >= waiting.since + pause else { return false }
                hasRested = true
                readyAt = nil
                return true
            }
        }
        waiting = (target, point, time)
        hasRested = false
        readyAt = time + pause
        return false
    }
}
