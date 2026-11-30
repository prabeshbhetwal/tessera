import AppKit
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
        let identities = disambiguated(raw)
        let uuids = Dictionary(grouping: raw.values.compactMap(\.uuid), by: { $0 })
        let displays = active.compactMap { number -> Display? in
            guard let identity = identities[number] else { return nil }
            let uuid = identity.uuid.flatMap { uuids[$0]?.count == 1 ? $0 : nil }
            return Display(number: number, key: identity.storageKey, bounds: CGDisplayBounds(number),
                           identity: identity, uuid: uuid)
        }
        return WindowTopology(primary: primary, displays: displays)
    }

    /// Single displays retain their persisted key. A simultaneous collision uses a distinct UUID where available,
    /// or the OS display number for the current attachment. The unsuffixed key belongs to neither twin.
    static func disambiguated(_ identities: [CGDirectDisplayID: DisplayID]) -> [CGDirectDisplayID: DisplayID] {
        var result = identities
        for group in Dictionary(grouping: identities, by: { $0.value.legacyStorageKey }).values where group.count > 1 {
            let uuids = Dictionary(grouping: group.compactMap { $0.value.uuid }, by: { $0 })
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
