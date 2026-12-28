import CoreGraphics
import Foundation

/// A rectangle as fractions of a usable frame. AppKit orientation: `y` is measured from the bottom.
public struct UnitRect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// Expresses `rect` as fractions of `usable`. A degenerate `usable` yields zeros rather than NaN/inf,
    /// which `JSONEncoder` would refuse to persist.
    public init(_ rect: CGRect, in usable: CGRect) {
        guard usable.width > 0, usable.height > 0 else {
            self.init(x: 0, y: 0, width: 0, height: 0)
            return
        }
        self.init(
            x: (rect.minX - usable.minX) / usable.width,
            y: (rect.minY - usable.minY) / usable.height,
            width: rect.width / usable.width,
            height: rect.height / usable.height
        )
    }

    public func absolute(in usable: CGRect) -> CGRect {
        CGRect(
            x: usable.minX + x * usable.width,
            y: usable.minY + y * usable.height,
            width: width * usable.width,
            height: height * usable.height
        )
    }
}

/// One app's remembered place within a split.
public struct Slot: Codable, Equatable, Sendable {
    public var bundleID: String
    public var rect: UnitRect

    public init(bundleID: String, rect: UnitRect) {
        self.bundleID = bundleID
        self.rect = rect
    }
}

/// Identifies an arrangement: a display plus the multiset of apps in it. App order never matters.
public struct SplitKey: Codable, Hashable, Sendable {
    public let display: String
    public let apps: [String]

    /// Stands in for a window without a bundle ID.
    public static let unknownApp = "?"

    /// `apps` is stored sorted with repeats kept; a window without a bundle ID becomes `unknownApp`.
    public init(display: String, bundleIDs: [String?]) {
        self.display = display
        self.apps = bundleIDs.map { $0 ?? Self.unknownApp }.sorted()
    }

    /// Re-runs the sorting init so a hand-edited or unsorted payload still equals a freshly built key.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            display: try container.decode(String.self, forKey: .display),
            bundleIDs: try container.decode([String].self, forKey: .apps)
        )
    }
}

public struct LearnedSplit: Codable, Equatable, Sendable {
    public var key: SplitKey
    public var slots: [Slot]
    public var updated: Date
    /// Absent in settings saved before Tessera tracked hand-resize frequency.
    public var resizePreferences: [SplitResizePreference]?
    /// The display's gap, in points, when the split was made (see `following`). Absent in splits saved before Tessera kept it.
    public var gap: Double?
    /// The size, in points, of the area `slots` are fractions of when `gap` was kept. On another size the divider's
    /// space scales with the slots, so without these it can't be told apart. Absent like `gap`.
    public var usableWidth: Double?
    public var usableHeight: Double?
    /// True once the user saved this split with Remember Split: it is never dropped to make room for another.
    public var pinned: Bool?

    public init(key: SplitKey, slots: [Slot], updated: Date, resizePreferences: [SplitResizePreference]? = nil,
                gap: Double? = nil, usableSize: CGSize? = nil, pinned: Bool? = nil) {
        self.key = key
        self.slots = slots
        self.updated = updated
        self.resizePreferences = resizePreferences
        self.gap = gap
        usableWidth = usableSize.map { Double($0.width) }
        usableHeight = usableSize.map { Double($0.height) }
        self.pinned = pinned
    }

    /// Whether `other` holds the same apps in the same order as `slots`, every edge within `tolerance` points once
    /// laid on `usable`. A re-learn that matches only repeats what is stored.
    public func matches(_ other: [Slot], usable: CGRect, tolerance: Double = 1) -> Bool {
        slots.count == other.count && zip(slots, other).allSatisfy { a, b in
            let (p, q) = (a.rect.absolute(in: usable), b.rect.absolute(in: usable))
            return a.bundleID == b.bundleID
                && [p.minX - q.minX, p.maxX - q.maxX, p.minY - q.minY, p.maxY - q.maxY].allSatisfy { abs($0) <= tolerance }
        }
    }

    /// Fraction of `usable` covered by `slots` once each slot is credited half of `gap` on every side.
    /// A full split with any display gap scores ~1.0; stale splits with empty strips or corners score lower.
    public func coverage(in usable: CGRect, gap: Double) -> Double {
        Self.coverage(of: slots.map { $0.rect.absolute(in: usable) }, in: usable, gap: gap)
    }

    /// Exact covered area fraction of `frames` inside `usable`, crediting half of `gap` along each edge so
    /// tight tiled layouts score 1.0 regardless of the display's gap size.
    public static func coverage(of frames: [CGRect], in usable: CGRect, gap: Double) -> Double {
        let total = Double(usable.width * usable.height)
        guard total.isFinite, total > 0, !frames.isEmpty else { return 0 }
        let pad = CGFloat(gap.isFinite ? max(0, gap) : 0) / 2
        let rects = frames.compactMap { frame -> CGRect? in
            let clipped = frame.insetBy(dx: -pad, dy: -pad).intersection(usable)
            guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return nil }
            return clipped
        }
        guard !rects.isEmpty else { return 0 }
        let xs = Array(Set(rects.flatMap { [$0.minX, $0.maxX] })).sorted()
        var covered = 0.0
        for index in 0..<(xs.count - 1) {
            let lo = xs[index], hi = xs[index + 1]
            guard hi > lo else { continue }
            let mid = (lo + hi) / 2
            let ys = rects.filter { $0.minX < mid && $0.maxX > mid }
                .map { ($0.minY, $0.maxY) }
                .sorted { $0.0 < $1.0 }
            guard var currentLo = ys.first?.0, var currentHi = ys.first?.1 else { continue }
            var height = 0.0
            for (yLo, yHi) in ys.dropFirst() {
                if yLo <= currentHi { currentHi = max(currentHi, yHi) }
                else { height += Double(currentHi - currentLo); currentLo = yLo; currentHi = yHi }
            }
            height += Double(currentHi - currentLo)
            covered += Double(hi - lo) * height
        }
        return min(1, max(0, covered / total))
    }
}

/// Whether a learned gap keeps its sequence index or travels with the slot it followed
/// when windows are applied in a different order from the one learned.
public enum SplitGapPlacement: String, Codable, CaseIterable, Equatable, Sendable {
    case staysInPlace, followsNeighbour
}

/// Where a newly opened window is tiled in: only beside windows already side by side, also wherever the apps now on
/// the display have a learned split, or on any display holding two or more apps (equal shares when no split is learned).
public enum SplitNewWindowScope: String, Codable, CaseIterable, Equatable, Sendable {
    case tiledDisplays = "existingGroups", rememberedSplits, everyDisplay

    /// "tiledDisplays" was the default before 0.2.0-beta.18 and left an empty display untiled for good, so a file that
    /// still holds it moves to `everyDisplay` once. Choosing the narrow scope again saves it under its new name.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        if raw == "tiledDisplays" { self = .everyDisplay; return }
        guard let value = Self(rawValue: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown scope \(raw)"))
        }
        self = value
    }
}

extension TesseraSettings {
    public static let maxNewWindowWait = 60
    /// `splitNewWindowWait` clamped to `0...maxNewWindowWait`.
    public var splitNewWindowWaitSeconds: Int { min(max(splitNewWindowWait, 0), Self.maxNewWindowWait) }
}

/// What the rest of a side-by-side group does when one of its windows is minimised.
public enum SplitMinimiseAction: String, Codable, CaseIterable, Equatable, Sendable {
    /// The others cover its space, as when it closes; restoring it tiles it back in, as a newly opened window.
    case retile
    /// Nothing moves, so restoring it puts it back in the space it left.
    case leaveSpace
}

/// How a gap behaves when a neighbouring slot grows.
public enum SplitGapWhenGrowing: String, Codable, CaseIterable, Equatable, Sendable {
    case fixed, shrinks
}

/// What happens when an automatic single-row join hits app minimum widths and won't fit on the display.
public enum SplitJoinOverflowAction: String, Codable, CaseIterable, Equatable, Sendable {
    /// Roll back cleanly once and keep the existing group intact.
    case keepIntact
    /// Try arranging the group in a multi-row grid when the display allows one; roll back cleanly if that won't fit either.
    case arrangeInGrid
}

/// Which displays rebalance neighbouring windows after a Ring or shortcut snap.
public enum SplitSnapRebalanceScope: String, Codable, CaseIterable, Equatable, Sendable {
    /// Only displays that already hold a tiled group; loose windows on an untiled display stay untouched.
    case tiledDisplays
    /// Any display, pulling loose visible windows into a balanced layout from the first snap.
    case everyDisplay
}

/// What happens when one window of a vertically stacked corner column closes.
public enum SplitCornerCloseAction: String, Codable, CaseIterable, Equatable, Sendable {
    /// Expand the remaining window(s) in that stacked column to full height while keeping other columns steady.
    case expandPartner
    /// Check for a full-coverage saved split for the surviving apps first, falling back to expanding the stacked window.
    case restoreSplit
}
