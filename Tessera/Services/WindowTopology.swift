import AppKit
import os
import TesseraCore

struct WindowTopology: Equatable, Sendable {
    struct Display: Equatable, Sendable {
        let number: CGDirectDisplayID
        let key: String
        let bounds: CGRect
        /// Usable AX bounds excluding menu bar, notch and Dock; falls back to `bounds` when unavailable.
        let visibleBounds: CGRect
        let identity: DisplayID?
        /// Nil if Core Graphics did not distinguish this UUID from another active display.
        let uuid: String?

        init(number: CGDirectDisplayID, key: String, bounds: CGRect, visibleBounds: CGRect? = nil,
             identity: DisplayID? = nil, uuid: String? = nil) {
            self.number = number
            self.key = key
            self.bounds = bounds
            self.visibleBounds = visibleBounds ?? bounds
            self.identity = identity
            self.uuid = uuid
        }

        var recovery: WindowPlacementSnapshot.Display {
            .init(key: key, bounds: bounds, visibleBounds: visibleBounds, uuid: uuid,
                  identityIsTransient: identity?.hasTransientStorageKey ?? false)
        }

        /// Excludes `visibleBounds` so Dock/menu-bar changes or initial cache population never trigger topology resets.
        static func == (lhs: Display, rhs: Display) -> Bool {
            lhs.number == rhs.number && lhs.key == rhs.key && lhs.bounds == rhs.bounds
                && lhs.identity == rhs.identity && lhs.uuid == rhs.uuid
        }
    }
    let primary: CGDirectDisplayID
    let displays: [Display]
    let keys: Set<String>

    init(primary: CGDirectDisplayID, displays: [Display]) {
        self.primary = primary
        self.displays = displays
        keys = Set(displays.map(\.key))
    }

    var primaryHeight: CGFloat { displays.first { $0.number == primary }?.bounds.height ?? 0 }
    var recoveryDisplays: [WindowPlacementSnapshot.Display] { displays.map(\.recovery) }

    func placement(_ frame: CGRect) -> WindowPlacementSnapshot {
        WindowPlacementSnapshot(frame: frame, display: display(containing: frame)?.recovery)
    }

    func key(containing frame: CGRect) -> String? { display(containing: frame)?.key }

    /// Like DisplayResolver, use the centre first and greatest overlap when the centre is off all screens.
    private func display(containing frame: CGRect) -> Display? {
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        if let hit = displays.first(where: { $0.bounds.contains(centre) }) { return hit }
        var largest: CGFloat = 0
        var match: Display?
        for display in displays {
            let intersection = display.bounds.intersection(frame)
            let area = intersection.isNull ? 0 : intersection.width * intersection.height
            if area > largest {
                largest = area
                match = display
            }
        }
        return match
    }

    func contains(_ display: DisplayContext) -> Bool {
        guard let screen = displays.first(where: { $0.key == display.id.storageKey }) else { return false }
        let expected = CoordinateSpace.fromAX(screen.bounds, primaryHeight: primaryHeight)
        return max(abs(expected.minX - display.frame.minX), abs(expected.maxX - display.frame.maxX),
                   abs(expected.minY - display.frame.minY), abs(expected.maxY - display.frame.maxY)) <= 1
    }

    /// Keep qualified keys stable across attachment changes without trusting a previously shared UUID.
    struct IdentityHistory: Sendable {
        var families: Set<String> = []
        private(set) var sharedUUIDs: Set<String> = []

        mutating func observe(_ identities: [CGDirectDisplayID: DisplayID]) {
            let families = Dictionary(grouping: identities.values, by: \.legacyStorageKey)
            for (key, displays) in families where displays.count > 1 { self.families.insert(key) }
            let uuids = Dictionary(grouping: identities.values.compactMap(\.uuid), by: { $0 })
            for (key, displays) in uuids where displays.count > 1 { sharedUUIDs.insert(key) }
        }

        func trustworthyUUID(for display: DisplayID) -> String? {
            display.uuid.flatMap { sharedUUIDs.contains($0) ? nil : $0 }
        }

        func identify(_ identities: [CGDirectDisplayID: DisplayID]) -> [CGDirectDisplayID: DisplayID] {
            WindowTopology.disambiguated(identities, knownFamilies: families, sharedUUIDs: sharedUUIDs)
        }
    }

    private static let identityHistory = OSAllocatedUnfairLock(initialState: IdentityHistory())
    private static let cachedVisibleBounds = OSAllocatedUnfairLock(initialState: [CGDirectDisplayID: (full: CGRect, visible: CGRect)]())

    /// Publishes AppKit-derived usable display bounds (in AX coordinates) for off-main topology snapshots.
    static func updateVisibleBounds(_ map: [CGDirectDisplayID: (full: CGRect, visible: CGRect)]) {
        cachedVisibleBounds.withLock { $0 = map }
    }

    @discardableResult
    static func registerQualifiedFamilies(in settings: TesseraSettings) -> Bool {
        func key(_ selector: DisplaySelector) -> String? {
            if case .id(let key) = selector { return key }
            return nil
        }
        let hotkeyKeys = settings.hotkeys.compactMap { binding -> String? in
            switch binding.command {
            case let .apply(_, selector), let .columns(_, selector), let .tileWindows(selector), let .tileEvenly(selector),
                 let .rememberSplit(selector), let .forgetSplit(selector): return key(selector)
            default: return nil
            }
        }
        let namedKeys = settings.cycles.compactMap { key($0.display) } + hotkeyKeys
        let storedKeys = Array(settings.displayOverrides.keys) + settings.learnedSplits.map(\.key.display) + namedKeys
            + settings.namedLayouts.flatMap { $0.places.map(\.display) }
        return registerQualifiedFamilies(from: storedKeys + (settings.soloLayouts?.keys.map { $0 } ?? []))
    }

    /// Returns whether `storageKeys` name a family of identical displays not known before.
    static func registerQualifiedFamilies(from storageKeys: [String]) -> Bool {
        let families = knownFamilies(from: storageKeys)
        return identityHistory.withLock { history in
            let before = history.families.count
            history.families.formUnion(families)
            return before != history.families.count
        }
    }

    static func knownFamilies(from keys: [String]) -> Set<String> {
        Set(keys.compactMap(DisplayID.qualifiedFamily(for:)))
    }

    static func system() -> WindowTopology {
        var count: UInt32 = 0
        let primary = CGMainDisplayID()
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return WindowTopology(primary: primary, displays: [])
        }
        let capacity = max(16, count)
        var numbers = [CGDirectDisplayID](repeating: 0, count: Int(capacity))
        guard CGGetActiveDisplayList(capacity, &numbers, &count) == .success else {
            return WindowTopology(primary: primary, displays: [])
        }
        let active = numbers.prefix(Int(count)).sorted()
        let raw = Dictionary(uniqueKeysWithValues: active.map { number in
            let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue()
            return (number, DisplayID(vendor: CGDisplayVendorNumber(number), model: CGDisplayModelNumber(number),
                                      serial: CGDisplaySerialNumber(number),
                                      uuid: uuid.map { CFUUIDCreateString(nil, $0) as String }))
        })
        let (identities, history) = identified(raw)
        let visibleMap = cachedVisibleBounds.withLock { $0 }
        let displays = active.compactMap { number -> Display? in
            guard let identity = identities[number] else { return nil }
            let bounds = CGDisplayBounds(number)
            let visible = visibleMap[number].flatMap { cached in
                max(abs(cached.full.minX - bounds.minX), abs(cached.full.maxX - bounds.maxX),
                    abs(cached.full.minY - bounds.minY), abs(cached.full.maxY - bounds.maxY)) <= 1 ? cached.visible : nil
            }
            return Display(number: number, key: identity.storageKey, bounds: bounds, visibleBounds: visible,
                           identity: identity, uuid: history.trustworthyUUID(for: identity))
        }
        return WindowTopology(primary: primary, displays: displays)
    }

    /// The displays as this process knows them, twins it has seen or been told of included.
    static func identified(_ raw: [CGDirectDisplayID: DisplayID]) -> (identities: [CGDirectDisplayID: DisplayID], history: IdentityHistory) {
        let history = identityHistory.withLock { history in
            history.observe(raw)
            return history
        }
        return (history.identify(raw), history)
    }

    /// A singleton keeps its legacy key until its hardware family is known to collide.
    /// A colliding family uses a distinct UUID where available,
    /// or the OS display number for the current attachment. The unsuffixed key belongs to neither twin.
    static func disambiguated(_ identities: [CGDirectDisplayID: DisplayID],
                              knownFamilies: Set<String> = [], sharedUUIDs: Set<String> = []) -> [CGDirectDisplayID: DisplayID] {
        var result = identities
        let uuids = Dictionary(grouping: identities.values.compactMap(\.uuid), by: { $0 })
        for (legacy, group) in Dictionary(grouping: identities, by: { $0.value.legacyStorageKey })
        where group.count > 1 || knownFamilies.contains(legacy) {
            for (number, identity) in group {
                let stable = identity.uuid.flatMap { uuids[$0]?.count == 1 && !sharedUUIDs.contains($0) ? $0 : nil }
                let suffix = stable.map { "uuid:\($0)" } ?? "display:\(number)"
                result[number] = DisplayID(vendor: identity.vendor, model: identity.model, serial: identity.serial,
                                           uuid: identity.uuid, disambiguator: suffix)
            }
        }
        return result
    }
}
