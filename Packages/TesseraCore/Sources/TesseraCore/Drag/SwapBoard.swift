import CoreGraphics

/// The tiled group a dragged window belongs to, read once when the drag begins. Works out what the pointer is over from
/// that alone, so following it asks no app anything.
public struct SwapBoard: Equatable, Sendable {
    /// A window in sight besides the dragged one, and which slot it holds; nil when it isn't one of the group.
    public struct Sighting: Equatable, Sendable {
        public let frame: CGRect
        public let slot: Int?

        public init(frame: CGRect, slot: Int?) {
            self.frame = frame
            self.slot = slot
        }
    }

    /// Where each window of the group stands, the dragged one first, at the slot it was picked up from.
    public let slots: [CGRect]
    /// Front to back.
    public let sightings: [Sighting]

    /// How far a window may stand from its slot and still be the one that was tiled there.
    public static let tolerance: CGFloat = 24

    /// Nil unless the windows are a tiled group: ones that merely don't overlap are left to be dragged as always.
    /// `reserved` is the space kept for windows away for now. `isSaved` says the group stands in its saved split, which
    /// may leave a gap on purpose.
    public init?(slots: [CGRect], sightings: [Sighting], reserved: [CGRect] = [], isSaved: Bool = false, usable: CGRect, gap: Double) {
        guard slots.count > 1,
              isSaved || LearnedSplit.coverage(of: slots + reserved, in: usable, gap: gap) >= SplitBalancer.fullCoverageThreshold else { return nil }
        self.slots = slots
        self.sightings = sightings
    }

    /// The slot to trade with for a window let go at `point`: that of the front window there, if it is one of the group.
    public func slot(at point: CGPoint) -> Int? {
        sightings.first { $0.frame.contains(point) }?.slot
    }

    /// Every window's frame once the dragged one has traded places with `slot`, in the order of `slots`.
    public func trading(with slot: Int) -> [CGRect] {
        guard slots.indices.contains(slot) else { return slots }
        var goals = slots
        goals.swapAt(0, slot)
        return goals
    }

    /// The smallest a window may end up: the group's own limit, or less where the group already holds a smaller one.
    public func minimumTileSize(_ configured: CGSize) -> CGSize {
        CGSize(width: slots.map(\.width).reduce(configured.width, min), height: slots.map(\.height).reduce(configured.height, min))
    }
}
