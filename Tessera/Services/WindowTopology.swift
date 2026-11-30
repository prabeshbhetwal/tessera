import AppKit
import os
import TesseraCore

struct WindowTopology: Equatable, Sendable {
    struct Display: Equatable, Sendable {
        let number: CGDirectDisplayID
        let key: String
        let bounds: CGRect
        let identity: DisplayID?
        /// Nil if Core Graphics did not distinguish this UUID from another active display.
        let uuid: String?

        init(number: CGDirectDisplayID, key: String, bounds: CGRect, identity: DisplayID? = nil, uuid: String? = nil) {
            self.number = number
            self.key = key
            self.bounds = bounds
            self.identity = identity
            self.uuid = uuid
        }

        var recovery: WindowPlacementSnapshot.Display {
            .init(key: key, bounds: bounds, uuid: uuid, identityIsTransient: identity?.hasTransientStorageKey ?? false)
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

    /// Keep a named twin’s qualified key across attachment changes. A saved qualified record also
    /// identifies the family on relaunch, without changing older singleton records on disk.
    private static let collisionFamilies = OSAllocatedUnfairLock(initialState: Set<String>())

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
        let families = knownFamilies(from: storedKeys)
        return collisionFamilies.withLock { observed in
            let before = observed.count
            observed.formUnion(families)
            return before != observed.count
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
        var numbers = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &numbers, &count) == .success else {
            return WindowTopology(primary: primary, displays: [])
        }
        let active = numbers.prefix(Int(count)).sorted()
        let raw = Dictionary(uniqueKeysWithValues: active.map { number in
            let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue()
            return (number, DisplayID(vendor: CGDisplayVendorNumber(number), model: CGDisplayModelNumber(number),
                                      serial: CGDisplaySerialNumber(number),
                                      uuid: uuid.map { CFUUIDCreateString(nil, $0) as String }))
        })
        let known = collisionFamilies.withLock { families in
            for (legacy, group) in Dictionary(grouping: raw.values, by: \.legacyStorageKey) where group.count > 1 {
                families.insert(legacy)
            }
            return families
        }
        let identities = disambiguated(raw, knownFamilies: known)
        let uuids = Dictionary(grouping: raw.values.compactMap(\.uuid), by: { $0 })
        let displays = active.compactMap { number -> Display? in
            guard let identity = identities[number] else { return nil }
            let uuid = identity.uuid.flatMap { uuids[$0]?.count == 1 ? $0 : nil }
            return Display(number: number, key: identity.storageKey, bounds: CGDisplayBounds(number),
                           identity: identity, uuid: uuid)
        }
        return WindowTopology(primary: primary, displays: displays)
    }

    /// A singleton keeps its legacy key until its hardware family is known to collide.
    /// A colliding family uses a distinct UUID where available,
    /// or the OS display number for the current attachment. The unsuffixed key belongs to neither twin.
    static func disambiguated(_ identities: [CGDirectDisplayID: DisplayID],
                              knownFamilies: Set<String> = []) -> [CGDirectDisplayID: DisplayID] {
        var result = identities
        let uuids = Dictionary(grouping: identities.values.compactMap(\.uuid), by: { $0 })
        for (legacy, group) in Dictionary(grouping: identities, by: { $0.value.legacyStorageKey })
        where group.count > 1 || knownFamilies.contains(legacy) {
            for (number, identity) in group {
                let stable = identity.uuid.flatMap { uuids[$0]?.count == 1 ? $0 : nil }
                let suffix = stable.map { "uuid:\($0)" } ?? "display:\(number)"
                result[number] = DisplayID(vendor: identity.vendor, model: identity.model, serial: identity.serial,
                                           uuid: identity.uuid, disambiguator: suffix)
            }
        }
        return result
    }
}
