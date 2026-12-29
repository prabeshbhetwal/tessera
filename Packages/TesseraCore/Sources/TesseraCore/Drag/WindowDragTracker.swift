import CoreGraphics

/// Follows one press of the mouse button at a time and decides whether it drags a window, and what letting go would do.
/// Pure: the caller looks windows up, draws and moves. Each lookup answers for the `press` it was asked for, so an answer
/// that comes late changes nothing. AppKit global coordinates; times in seconds on any one clock.
public struct WindowDragTracker {
    /// What letting go now would do.
    public enum Goal: Equatable, Sendable {
        case snap(EdgeSnapTarget)
        /// Trade places with the window in this slot of the `SwapBoard`.
        case swap(slot: Int)
    }

    /// What a drag may do, worked out once it is known which window moves.
    public struct Plan: Equatable, Sendable {
        public var displays: [DisplayContext]
        public var snap: DragSnapSettings
        public var system: SystemTiling
        public var board: SwapBoard?

        public init(displays: [DisplayContext], snap: DragSnapSettings, system: SystemTiling, board: SwapBoard?) {
            self.displays = displays
            self.snap = snap
            self.system = system
            self.board = board
        }
    }

    public enum Action: Equatable, Sendable {
        /// The button went down: list the windows now, and find the front one at this point (`found`).
        case look(CGPoint)
        /// Read the window's frame again (`measured`).
        case measure
        /// The window moves with the pointer: work out the `Plan` (`prepared`).
        case began
        /// Call `rested` at this time.
        case wait(until: Double)
        /// Show where the window would go; nil when letting go would leave it where it is.
        case show(Goal?)
        case drop(Goal)
        /// A drag that `began` is over, with nothing to do.
        case ended
    }

    /// `following` holds where the window stood as the button went down.
    private enum Phase { case idle, pressed, following(CGRect), dragging, spent }

    /// The window must really have moved this far to count as dragged, however far the pointer has gone.
    static let minimumMove: CGFloat = 4
    static let measureInterval = 0.05
    /// A window that hasn't moved after this many looks isn't being dragged: text is being selected, or a file moved.
    static let maxMeasures = 20

    /// Counts presses of the button.
    public private(set) var press = 0
    /// The pointer has moved since the button went down.
    public var hasMoved: Bool { firstMove != nil }
    public var isDragging: Bool { if case .dragging = phase { true } else { false } }

    private var phase = Phase.idle
    private var origin = CGPoint.zero
    private var pointer = CGPoint.zero
    private var hasOption = false
    /// When the pointer first moved with the button down: a window seen after that may have moved already.
    private var firstMove: Double?
    /// When the windows were listed for this press.
    private var seenAt = 0.0
    private var isMeasuring = false
    private var measures = 0
    private var nextMeasure = 0.0
    private var plan: Plan?
    private var rest = EdgeRest()
    private var shown: Goal?
    private var missedChecks = 0

    public init() {}

    public mutating func down(at point: CGPoint) -> [Action] {
        // Still following the last press: its release was never seen.
        let actions = cancel()
        self = Self(after: press)
        phase = .pressed
        origin = point
        pointer = point
        return actions + [.look(point)]
    }

    private init(after press: Int) { self.press = press + 1 }

    public mutating func dragged(to point: CGPoint, time: Double, option: Bool = false) -> [Action] {
        pointer = point
        hasOption = option
        if firstMove == nil {
            firstMove = time
            // This event was held up: it happened before the windows were listed.
            if case .following = phase, time < seenAt { phase = .spent }
        }
        switch phase {
        case .following:
            guard !isMeasuring, time >= nextMeasure, hypot(point.x - origin.x, point.y - origin.y) >= Self.minimumMove else { return [] }
            guard measures < Self.maxMeasures else { phase = .spent; return [] }
            isMeasuring = true
            measures += 1
            nextMeasure = time + Self.measureInterval
            return [.measure]
        case .dragging: return refresh(time)
        case .idle, .pressed, .spent: return []
        }
    }

    /// `frame` is the front window at the press, as it stood at `time`; nil with none there. One seen only after the drag
    /// began may have moved already, so this press is left alone rather than guessed about.
    public mutating func found(_ frame: CGRect?, at time: Double, press: Int) -> [Action] {
        guard press == self.press, case .pressed = phase else { return [] }
        seenAt = time
        phase = if let frame, firstMove.map({ time <= $0 }) ?? true { .following(frame) } else { .spent }
        return []
    }

    /// Only a window that has moved, the way the pointer went and no further, is being dragged. It may lag well behind.
    /// One that stays put (text being selected, a file being moved) never is.
    public mutating func measured(_ frame: CGRect?, press: Int) -> [Action] {
        guard press == self.press, case let .following(before) = phase else { return [] }
        isMeasuring = false
        guard let frame, !Self.isResized(before, frame) else { phase = .spent; return [] }
        let moved = CGVector(dx: frame.minX - before.minX, dy: frame.minY - before.minY)
        let travelled = CGVector(dx: pointer.x - origin.x, dy: pointer.y - origin.y)
        guard hypot(moved.dx, moved.dy) >= Self.minimumMove, moved.dx * travelled.dx + moved.dy * travelled.dy > 0,
              hypot(moved.dx, moved.dy) <= hypot(travelled.dx, travelled.dy) + 24 else { return [] }
        phase = .dragging
        return [.began]
    }

    /// Dragging an edge changes the size, and is never a swap or a snap.
    public static func isResized(_ before: CGRect, _ now: CGRect) -> Bool {
        abs(before.width - now.width) > 2 || abs(before.height - now.height) > 2
    }

    /// Nil when this window must be left alone.
    public mutating func prepared(_ plan: Plan?, press: Int, time: Double) -> [Action] {
        guard press == self.press, isDragging else { return [] }
        guard let plan else { return cancel() }
        self.plan = plan
        return refresh(time)
    }

    public mutating func rested(press: Int, time: Double) -> [Action] {
        press == self.press && isDragging ? refresh(time) : []
    }

    /// Whether the button is really down, asked every so often while a window is dragged. Two misses in a row mean that
    /// its release was lost; after one, the release may only be on its way.
    public mutating func checked(isDown: Bool, press: Int) -> [Action] {
        guard press == self.press, isDragging else { return [] }
        missedChecks = isDown ? 0 : missedChecks + 1
        return missedChecks < 2 ? [] : cancel()
    }

    public mutating func up(at point: CGPoint, time: Double, option: Bool = false) -> [Action] {
        defer { phase = .idle }
        guard isDragging else { return [] }
        let promised = shown
        pointer = point
        hasOption = option
        _ = refresh(time)
        // Only what was on screen before the button came up.
        guard let promised, shown == promised else { return [.ended] }
        return [.drop(promised)]
    }

    /// Esc, a locked screen, a change of displays: this drag does nothing more, however it goes on.
    public mutating func cancel() -> [Action] {
        defer { if case .idle = phase {} else { phase = .spent } }
        return isDragging ? [.ended] : []
    }

    /// ⌥ came up or went down: what letting go would do changes with it, though the pointer hasn't moved.
    public mutating func optionChanged(_ option: Bool, time: Double) -> [Action] {
        hasOption = option
        return isDragging ? refresh(time) : []
    }

    private mutating func refresh(_ time: Double) -> [Action] {
        guard let plan else { return [] }
        var goal: Goal?, actions: [Action] = []
        // With ⌥ held macOS tiles by itself, wherever the pointer is. A rest before that no longer counts afterwards.
        if hasOption && plan.system.option { rest.reset() }
        else {
            let edge = EdgeSnap.target(at: pointer, on: plan.displays, settings: plan.snap, system: plan.system)
            let wasReadyAt = rest.readyAt
            if rest.allows(edge, at: pointer, time: time, pause: plan.snap.sharedEdgePause) { goal = edge.map(Goal.snap) }
            if let ready = rest.readyAt, ready != wasReadyAt { actions.append(.wait(until: ready)) }
            if edge == nil, !EdgeSnap.systemActs(at: pointer, on: plan.displays, system: plan.system) {
                goal = plan.board?.slot(at: pointer).map { .swap(slot: $0) }
            }
        }
        if goal != shown {
            shown = goal
            actions.append(.show(goal))
        }
        return actions
    }
}
