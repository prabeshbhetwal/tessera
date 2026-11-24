import CoreGraphics
import Foundation

/// A size the person directly chose for a window, with its observation count and most recent frame.
public struct SplitResizePreference: Codable, Equatable, Sendable {
    public var slot: Slot
    public var count: Int
    public var updated: Date

    public init(slot: Slot, count: Int, updated: Date) {
        self.slot = slot
        self.count = count
        self.updated = updated
    }

    static let sizeTolerance: Double = 8
    static let maximumCount = 1_000_000
    static let capacity = 64
}

extension LearnedSplit {
    /// Records the directly resized window once, retaining counts even as the split's latest slots change.
    public mutating func recordResize(_ slot: Slot, usable: CGRect) {
        guard slot.bundleID != SplitKey.unknownApp, key.apps.contains(slot.bundleID),
              slot.rect.isUsableForRestoration, usable.width > 0, usable.height > 0 else { return }
        let matchingSlots = slots.filter { $0.bundleID == slot.bundleID }
        let currentSlot = Self.closestSlot(to: slot.rect, among: matchingSlots)
        let (size, tolerance) = (slot.rect.absolute(in: usable).size, SplitResizePreference.sizeTolerance)

        var preferences = resizePreferences ?? []
        let match = preferences.lastIndex { observation in
            guard observation.slot.bundleID == slot.bundleID, observation.count > 0,
                  observation.slot.rect.isUsableForRestoration else { return false }
            let other = observation.slot.rect.absolute(in: usable).size
            return abs(size.width - other.width) <= tolerance && abs(size.height - other.height) <= tolerance
                && (matchingSlots.count < 2
                    || Self.closestSlot(to: observation.slot.rect, among: matchingSlots) == currentSlot)
        }
        var count = 1
        if let match {
            count = min(preferences.remove(at: match).count, SplitResizePreference.maximumCount - 1) + 1
        }
        preferences.append(SplitResizePreference(slot: slot, count: count, updated: updated))
        resizePreferences = Array(preferences.suffix(SplitResizePreference.capacity))
    }

    static func closestSlot(to rect: UnitRect, among slots: [Slot]) -> Int? {
        slots.indices.min { rect.centreDistance(to: slots[$0].rect) < rect.centreDistance(to: slots[$1].rect) }
    }
}

extension UnitRect {
    var isUsableForRestoration: Bool {
        x.isFinite && y.isFinite && width.isFinite && height.isFinite
            && x >= 0 && y >= 0 && width > 0 && height > 0 && x + width <= 1.0001 && y + height <= 1.0001
    }

    func centreDistance(to other: Self) -> Double {
        let dx = x + width / 2 - (other.x + other.width / 2)
        let dy = y + height / 2 - (other.y + other.height / 2)
        return dx * dx + dy * dy
    }
}
