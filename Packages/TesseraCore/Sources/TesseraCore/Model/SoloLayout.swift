import CoreGraphics
import Foundation

public enum SoloMode: String, Codable, CaseIterable, Sendable {
    case fill, keep, third, half, twoThirds, custom
}

/// Single-window defaults and app-specific choices for one display.
public struct SoloLayout: Codable, Equatable, Sendable {
    /// Maximum entries kept in `apps` and `keepApps` each, keeping persisted settings bounded like `SplitMemory`.
    public static let capacity = 200

    public var mode: SoloMode = .fill
    public var learn = false
    public var restoreOnOpen = false
    public var custom: UnitRect?
    public var apps: [String: UnitRect] = [:]
    public var keepApps: Set<String> = []

    public init() {}

    /// A partial display entry inherits defaults for any omitted preferences.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        mode = try values.decodeIfPresent(SoloMode.self, forKey: .mode) ?? mode
        learn = try values.decodeIfPresent(Bool.self, forKey: .learn) ?? learn
        restoreOnOpen = try values.decodeIfPresent(Bool.self, forKey: .restoreOnOpen) ?? restoreOnOpen
        custom = try values.decodeIfPresent(UnitRect.self, forKey: .custom)
        apps = try values.decodeIfPresent([String: UnitRect].self, forKey: .apps) ?? apps
        keepApps = try values.decodeIfPresent(Set<String>.self, forKey: .keepApps) ?? keepApps
    }

    /// A nil target leaves the current frame untouched. Learning controls observation, never playback.
    public func target(for bundleID: String?, current: CGRect, usable: CGRect) -> CGRect? {
        guard Self.hasArea(usable) else { return nil }
        if let bundleID, Self.isValidKey(bundleID) {
            if keepApps.contains(bundleID) { return nil }
            if let saved = apps[bundleID]?.soloFrame(in: usable) { return saved }
        }

        let width: CGFloat
        switch mode {
        case .fill: return usable
        case .keep: return nil
        case .third: width = usable.width / 3
        case .half: width = usable.width / 2
        case .twoThirds: width = usable.width / 3 * 2
        case .custom: return custom?.soloFrame(in: usable)
        }
        return CGRect(x: usable.minX + (usable.width - width) / 2, y: usable.minY, width: width, height: usable.height)
    }

    /// Saved app-specific frame for `bundleID`, ignoring display defaults and returning nil for `keepApps`.
    public func appTarget(for bundleID: String?, usable: CGRect) -> CGRect? {
        guard Self.hasArea(usable), let bundleID, Self.isValidKey(bundleID),
              !keepApps.contains(bundleID) else { return nil }
        return apps[bundleID]?.soloFrame(in: usable)
    }

    /// Validated unit rectangle for `frame` clipped inside `usable`, or nil if invalid.
    public static func unitRect(for frame: CGRect, usable: CGRect) -> UnitRect? {
        guard hasArea(usable), hasArea(frame) else { return nil }
        let clipped = frame.intersection(usable)
        guard hasArea(clipped) else { return nil }
        var rect = UnitRect(clipped, in: usable)
        // Rounding the position and size separately can put the far edge just past one.
        if rect.x + rect.width > 1 { rect.width = 1 - rect.x }
        if rect.y + rect.height > 1 { rect.height = 1 - rect.y }
        return rect.isValidSoloRect ? rect : nil
    }

    /// Explicit saves work even when automatic learning is off. Only a valid save clears a keep exception.
    @discardableResult
    public mutating func remember(_ frame: CGRect, for bundleID: String, usable: CGRect) -> Bool {
        guard Self.isValidKey(bundleID), let rect = Self.unitRect(for: frame, usable: usable) else { return false }

        let cleared = keepApps.remove(bundleID) != nil
        if let old = apps[bundleID], old.isValidSoloRect, old.matchesSoloRect(rect) {
            enforceCapacity(preserving: bundleID)
            return cleared
        }
        apps[bundleID] = rect
        enforceCapacity(preserving: bundleID)
        return true
    }

    /// Marks `bundleID` as kept in place on this display, clearing any saved frame and preserving it at capacity.
    @discardableResult
    public mutating func keep(_ bundleID: String) -> Bool {
        guard Self.isValidKey(bundleID) else { return false }
        let removedSaved = apps.removeValue(forKey: bundleID) != nil
        let inserted = keepApps.insert(bundleID).inserted
        enforceCapacity(preserving: bundleID)
        return removedSaved || inserted
    }

    /// Caps `apps` and `keepApps` deterministically to `capacity` entries each.
    public mutating func enforceCapacity(preserving keptKey: String? = nil) {
        let preserved: Set<String> = keptKey.map { [$0] } ?? []
        enforceCapacity(preservingApps: preserved, preservingKeepApps: preserved)
    }

    /// Caps `apps` and `keepApps` deterministically to `capacity` entries each, evicting non-preserved entries first.
    mutating func enforceCapacity(preservingApps: Set<String>, preservingKeepApps: Set<String>, priorityKey: String? = nil) {
        Self.trim(&apps, limit: Self.capacity, preserving: preservingApps, priorityKey: priorityKey)
        Self.trim(&keepApps, limit: Self.capacity, preserving: preservingKeepApps, priorityKey: priorityKey)
    }

    private static func trim(_ apps: inout [String: UnitRect], limit: Int,
                             preserving preferred: Set<String>, priorityKey: String?) {
        guard apps.count > limit else { return }
        var protected = preferred
        if let priorityKey { protected.insert(priorityKey) }
        for victim in apps.keys.filter({ !protected.contains($0) }).sorted().prefix(apps.count - limit) {
            apps.removeValue(forKey: victim)
        }
        guard apps.count > limit else { return }
        for victim in apps.keys.filter({ $0 != priorityKey }).sorted().prefix(apps.count - limit) {
            apps.removeValue(forKey: victim)
        }
    }

    private static func trim(_ keepApps: inout Set<String>, limit: Int,
                             preserving preferred: Set<String>, priorityKey: String?) {
        guard keepApps.count > limit else { return }
        var protected = preferred
        if let priorityKey { protected.insert(priorityKey) }
        for victim in keepApps.filter({ !protected.contains($0) }).sorted().prefix(keepApps.count - limit) {
            keepApps.remove(victim)
        }
        guard keepApps.count > limit else { return }
        for victim in keepApps.filter({ $0 != priorityKey }).sorted().prefix(keepApps.count - limit) {
            keepApps.remove(victim)
        }
    }

    public static func isValidKey(_ key: String) -> Bool {
        !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && key != SplitKey.unknownApp && !DisplayID.isTransientStorageKey(key)
    }

    private static func hasArea(_ frame: CGRect) -> Bool {
        // CGRect.width and .height can standardise negative sizes.
        !frame.isInfinite && frame.size.width > 0 && frame.size.height > 0
            && frame.origin.x.isFinite && frame.origin.y.isFinite && frame.maxX.isFinite && frame.maxY.isFinite
    }
}

extension UnitRect {
    var isValidSoloRect: Bool {
        isUsableForRestoration && x < 1 && y < 1
    }

    fileprivate func soloFrame(in usable: CGRect) -> CGRect? {
        guard isValidSoloRect else { return nil }
        let frame = absolute(in: usable).intersection(usable)
        return frame.isEmpty ? nil : frame
    }

    fileprivate func matchesSoloRect(_ other: UnitRect) -> Bool {
        abs(x - other.x) <= 1e-9 && abs(y - other.y) <= 1e-9
            && abs(width - other.width) <= 1e-9 && abs(height - other.height) <= 1e-9
    }
}
