import CoreGraphics

/// How a Ring or shortcut snap moves the windows around it. The snap and its preview both ask here, so the preview shows
/// the frames the snap will write.
public enum SnapBalance {
    /// `SplitBalancer.isFocusMove` on `display`: Maximise and Centre leave the neighbours alone.
    public static func isFocusMove(_ goal: CGRect, on display: DisplayContext) -> Bool {
        SplitBalancer.isFocusMove(goal, usable: usable(display), gap: display.profile.gap)
    }

    /// Frames for the snapped window and then `others`, in order, once it has `goal` on `display`. Nil when the others
    /// stay where they are.
    public static func makingRoom(for goal: CGRect, from current: CGRect, others: [CGRect], on display: DisplayContext,
                                  assumeLoose: Bool) -> [CGRect]? {
        guard !others.isEmpty else { return nil }
        let limits = GroupTiling.limits(on: display)
        return SplitBalancer.rebalanceAfterSnap(
            targetIndex: 0, goal: goal, currentFrames: [current] + others, usable: usable(display),
            gap: display.profile.gap, portrait: display.range.isPortrait,
            minimumTileSize: GroupTiling.minimumTileSize(on: display),
            maxColumns: limits.effectiveColumns, maxRows: limits.effectiveRows,
            allowsOverflowStacking: (display.profile.groupLayout?.preference ?? .automatic) != .sideBySide,
            mruOrder: Array(0...others.count), assumeLoose: assumeLoose)
    }

    /// Frames for `survivors`, in order, once the window at `current` has left their tiled `display` for another one.
    /// Nil when they stay where they are.
    public static func fillingSpace(leftBy current: CGRect, survivors: [CGRect], on display: DisplayContext) -> [CGRect]? {
        guard !survivors.isEmpty,
              let plan = SplitBalancer.rebalanceAfterClose(
                survivors: survivors, closed: [current], usable: usable(display), gap: display.profile.gap,
                portrait: display.range.isPortrait),
              meetsMinimum(plan.frames, on: display) else { return nil }
        return plan.frames
    }

    /// Whether every frame is at least the display's smallest tile. The snap puts neighbours back when one isn't.
    static func meetsMinimum(_ frames: [CGRect], on display: DisplayContext) -> Bool {
        let floor = GroupTiling.minimumTileSize(on: display)
        return frames.allSatisfy { $0.width + 2 >= floor.width && $0.height + 2 >= floor.height }
    }

    private static func usable(_ display: DisplayContext) -> CGRect {
        GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
    }
}

/// The sizes a window is known to refuse, from the times it landed at another size than it was given, and the smallest it
/// is known to take. macOS doesn't say what an app's limits are, so nothing is known until it has been asked.
public struct WindowSizeLimits: Equatable, Sendable {
    public private(set) var minimum = CGSize.zero
    public private(set) var maximum = CGSize(width: CGFloat.infinity, height: .infinity)
    /// The smallest width and height the window has had.
    public private(set) var smallest = CGSize(width: CGFloat.infinity, height: .infinity)
    /// Ordinary apps go down to this size. It lets a first half or quarter of a laptop display show, but not a third.
    static let ordinary = CGSize(width: 640, height: 400)

    public init() {}

    /// What another window of the same app can be taken to refuse. The sizes this one took say nothing about that one.
    public var refusals: WindowSizeLimits {
        var limits = self
        limits.smallest = WindowSizeLimits().smallest
        return limits
    }

    /// The window had `size`, so a limit that rules it out no longer holds.
    public mutating func saw(_ size: CGSize) {
        func update(_ side: WritableKeyPath<CGSize, CGFloat>) {
            let size = size[keyPath: side]
            if size < minimum[keyPath: side] - 2 { minimum[keyPath: side] = 0 }
            if size > maximum[keyPath: side] + 2 { maximum[keyPath: side] = .infinity }
            smallest[keyPath: side] = min(smallest[keyPath: side], size)
        }
        update(\.width)
        update(\.height)
    }

    /// `shortfall` is how far under its goal an app may land just by rounding, as Terminal does to whole characters.
    public mutating func learn(asked: CGSize, landed: CGSize, shortfall: CGFloat) {
        saw(landed)
        func update(_ side: WritableKeyPath<CGSize, CGFloat>) {
            let asked = asked[keyPath: side], landed = landed[keyPath: side]
            if landed > asked + 2 {
                minimum[keyPath: side] = landed
                smallest[keyPath: side] = landed
            }
            if landed < asked - shortfall { maximum[keyPath: side] = landed }
        }
        update(\.width)
        update(\.height)
    }

    public func allow(_ size: CGSize) -> Bool {
        size.width >= minimum.width - 2 && size.height >= minimum.height - 2
            && size.width <= maximum.width + 2 && size.height <= maximum.height + 2
    }

    /// Whether a neighbour now at `current` can be shown at `size`: it hasn't refused it, and in each direction it isn't
    /// shrinking, has been that small before, or stays at a size ordinary apps take.
    /// shortcut: a window with a minimum above `ordinary` that has never been tried is still shown at a size the snap then
    /// takes back, once. Read the minimum instead if macOS ever reports one.
    public func expects(_ size: CGSize, from current: CGSize) -> Bool {
        func fits(_ side: KeyPath<CGSize, CGFloat>) -> Bool {
            size[keyPath: side] + 2 >= min(current[keyPath: side], smallest[keyPath: side], Self.ordinary[keyPath: side])
        }
        return allow(size) && fits(\.width) && fits(\.height)
    }
}

/// The windows around the one the Ring will move, read when it opens and again when they change. Each selection is worked
/// out from these alone, so following the pointer asks no app anything.
public struct SnapSurroundings: Equatable, Sendable {
    public struct Neighbour: Equatable, Sendable {
        public let frame: CGRect
        public let limits: WindowSizeLimits

        public init(frame: CGRect, limits: WindowSizeLimits = WindowSizeLimits()) {
            self.frame = frame
            self.limits = limits
        }
    }

    public struct Group: Equatable, Sendable {
        public let neighbours: [Neighbour]
        /// The windows aren't a tiled group: they are only the ones in sight on the display.
        public let isLoose: Bool
        /// The window about to move is one of this display's tiled group, so the others take its space when it leaves.
        public let holdsWindow: Bool
        /// False when a window couldn't be read or was still moving: nothing is shown for a snap that involves it.
        public let isCertain: Bool

        public init(neighbours: [Neighbour] = [], isLoose: Bool = false, holdsWindow: Bool = false, isCertain: Bool = true) {
            self.neighbours = neighbours
            self.isLoose = isLoose
            self.holdsWindow = holdsWindow
            self.isCertain = isCertain
        }
    }

    public let current: CGRect
    public let limits: WindowSizeLimits
    /// By `DisplayID.storageKey`. A display that hasn't been read yet has none.
    public var groups: [String: Group] = [:]

    public init(current: CGRect, limits: WindowSizeLimits = WindowSizeLimits()) {
        self.current = current
        self.limits = limits
    }

    /// `nearby` windows in sight on one display, for the examples in Settings, which take any size.
    public init(current: CGRect, nearby: [CGRect], on display: DisplayContext) {
        self.init(current: current)
        var limits = WindowSizeLimits()
        limits.saw(.zero)
        groups[display.id.storageKey] = Group(neighbours: nearby.map { Neighbour(frame: $0, limits: limits) }, isLoose: true)
    }

    /// Where the neighbours that would move for a snap to `goal` end up, on both displays when it changes display.
    /// Empty when none would, or when that isn't certain: the snap puts every neighbour back if one doesn't fit, so a
    /// doubt about one is a doubt about all of them.
    public func neighbourGoals(for goal: CGRect, displays: [DisplayContext]) -> [CGRect] {
        guard let destination = displays.display(at: CGPoint(x: goal.midX, y: goal.midY)),
              let group = groups[destination.id.storageKey], group.isCertain, limits.allow(goal.size),
              !SnapBalance.isFocusMove(goal, on: destination),
              let frames = SnapBalance.makingRoom(for: goal, from: current, others: group.neighbours.map(\.frame),
                                                  on: destination, assumeLoose: group.isLoose),
              SnapBalance.meetsMinimum(Array(frames.dropFirst()), on: destination) else { return [] }
        var moves = Array(zip(group.neighbours, frames.dropFirst()))
        if let source = displays.display(at: CGPoint(x: current.midX, y: current.midY)), source.id != destination.id {
            guard let left = groups[source.id.storageKey] else { return [] }
            if left.holdsWindow {
                guard left.isCertain else { return [] }
                if let filled = SnapBalance.fillingSpace(leftBy: current, survivors: left.neighbours.map(\.frame), on: source) {
                    moves += zip(left.neighbours, filled)
                }
            }
        }
        guard moves.allSatisfy({ $0.0.limits.expects($0.1.size, from: $0.0.frame.size) }) else { return [] }
        return moves.filter { !Self.same($0.0.frame, $0.1) }.map(\.1)
    }

    /// Within the 2 pt apps round by.
    private static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }
}
