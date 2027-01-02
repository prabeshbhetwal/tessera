import Foundation

/// Upgrades settings JSON written by an older build, or repaired by hand (M2 spec §7). Works on the raw
/// JSON so no user value is ever re-derived: it only adds the keys the file lacks, taking their values
/// from `TesseraSettings.defaults`, and brings `schemaVersion` up to date.
///
/// New settings in the shared structure load with their defaults without a schema bump. Values inside
/// user-keyed maps such as display overrides supply their own decoding defaults.
public enum SettingsMigration {
    private struct CachedDefaults: @unchecked Sendable {
        let root: [String: Any]
        let elementTemplates: [String: [String: Any]]
    }

    /// Missing keys inside the root object come from `TesseraSettings.defaults`; missing keys inside each
    /// custom theme come from the Default theme (its `name` is never missing).
    private static let cachedDefaults: CachedDefaults = {
        let encoder = JSONEncoder()
        let root = ((try? encoder.encode(TesseraSettings.defaults))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
        let theme = ((try? encoder.encode(Theme.default))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
        return CachedDefaults(root: root, elementTemplates: ["customThemes": theme])
    }()

    /// Any file whose `schemaVersion` this build can read (1...current) comes back complete. `migratedFrom`
    /// is the old version when it changed, nil when only missing keys were filled or nothing was done.
    /// A missing, non-integer or newer version comes back untouched with `migratedFrom == nil`; the
    /// decoder and validation decide whether it is usable. Throws only when `data` is not a JSON object.
    public static func migrate(_ data: Data) throws -> (data: Data, migratedFrom: Int?) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SettingsError.invalid("Settings file is not a JSON object.")
        }
        return try migrate(object: object, originalData: data)
    }

    /// Like JSONDecoder, accepts integral JSON numbers (including 1.0 and 1e0) and rejects booleans and fractions.
    static func schemaVersion(in object: [String: Any]) -> Int? {
        guard let number = object["schemaVersion"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let value = number.intValue
        guard number.doubleValue == Double(value) else { return nil }
        return value
    }

    static func migrate(object: [String: Any], originalData: Data) throws -> (data: Data, migratedFrom: Int?) {
        let current = SettingsValidation.currentSchemaVersion
        guard let version = schemaVersion(in: object), (1...current).contains(version) else {
            return (originalData, nil)
        }

        let defaults = cachedDefaults
        var filled = object
        var added = fill(&filled, from: defaults.root)
        // Arrays of objects have no default element to copy from, so name a template for each.
        // Iterate heterogeneous `[Any]` so one corrupt element never skips migration for valid siblings.
        for (key, template) in defaults.elementTemplates {
            guard var elements = filled[key] as? [Any] else { continue }
            var arrayChanged = false
            for i in elements.indices {
                guard var element = elements[i] as? [String: Any] else { continue }
                // A theme saved before the preview had its own colour kept using its accent; keep that look.
                if key == "customThemes", element["previewHex"] == nil, let accent = element["accentHex"] {
                    element["previewHex"] = accent
                    arrayChanged = true
                }
                if fill(&element, from: template) { arrayChanged = true }
                elements[i] = element
            }
            if arrayChanged {
                filled[key] = elements
                added = true
            }
        }
        guard added || version < current else { return (originalData, nil) }
        filled["schemaVersion"] = current
        let bytes = try JSONSerialization.data(withJSONObject: filled, options: [.prettyPrinted, .sortedKeys])
        return (bytes, version < current ? version : nil)
    }

    /// Adds every key of `defaults` that `object` lacks and recurses into nested objects. Arrays and
    /// user-keyed maps (display overrides) are left as they are. True when anything was added.
    private static func fill(_ object: inout [String: Any], from defaults: [String: Any]) -> Bool {
        var added = false
        for (key, value) in defaults {
            if object[key] == nil {
                object[key] = value
                added = true
            } else if var nested = object[key] as? [String: Any], let nestedDefaults = value as? [String: Any],
                      fill(&nested, from: nestedDefaults) {
                object[key] = nested
                added = true
            }
        }
        return added
    }
}
