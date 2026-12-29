import Foundation

/// Decodes settings JSON so one value this build can't read costs only that value, not the whole file (a file
/// written by a newer beta after a rollback, or a hand edit slightly wrong). Each failed decode names the bad value's
/// path: the value goes back to its default, or the user item holding it (a hotkey, a theme, …) is dropped, and
/// decoding runs again. Works on the raw JSON like `SettingsMigration`, so the model types keep synthesised Codable
/// and a valid file decodes exactly as before.
enum LenientSettingsDecoder {
    /// Top-level lists and maps of things the user made, with the name of one element. A bad element is dropped
    /// (or, for a key with an obvious default, given that default), never the whole list.
    private static let items: [String: String] = [
        "hotkeys": "hotkey", "cycles": "cycle", "customThemes": "custom theme", "learnedSplits": "learned split",
        "namedLayouts": "named layout",
        "excludedBundleIDs": "excluded app", "autoTileExcludedBundleIDs": "never-auto-tile app",
        "displayOverrides": "display setting",
    ]

    /// Top-level and nested optional dictionary keys omitted by `JSONEncoder` when nil. Removing an unreadable
    /// value lets `Codable` decode it as nil (its default), matching `TesseraSettings.defaults`.
    private static let optionalRootPaths: Set<String> = [
        "settingsWindowOnTop",
        "ring.boundary",
        "ring.columnNumbers",
        "ring.pointingHint",
        "ring.pointingHintsSeen",
        "ring.selectionMotion",
        "preview.previewStyle",
        "preview.outlineCurrent",
        "preview.outlineNeighbourGoals",
    ]

    /// Optional dictionary keys inside user-item templates (`customThemes`, …) that default to nil when absent.
    private static let optionalItemPaths: [String: Set<String>] = [
        "customThemes": ["preview.previewStyle", "preview.outlineCurrent", "preview.outlineNeighbourGoals"],
        "learnedSplits": ["gap", "usableWidth", "usableHeight", "pinned"],
    ]

    private struct CachedBaseline: @unchecked Sendable {
        let defaults: [String: Any]
        let templates: [String: [String: Any]]
    }

    private static let baseline: CachedBaseline = {
        let defaults = encodeJSONObject(TesseraSettings.defaults)
        var display = encodeJSONObject(DisplayProfile(columns: 1, groupLayout: .defaults))
        display["columns"] = nil
        let binding = encodeJSONObject(HotkeyBinding(id: "", hotkey: Hotkey(keyCode: 0, modifiers: []), command: .undo))
        let cycle = encodeJSONObject(Cycle(name: "", steps: []))
        let templates: [String: [String: Any]] = [
            "customThemes": encodeJSONObject(Theme.default),
            "displayOverrides": display,
            "hotkeys": ["enabled": binding["enabled"] ?? true],
            "cycles": ["display": cycle["display"] ?? [String: Any]()],
        ]
        return CachedBaseline(defaults: defaults, templates: templates)
    }()

    private static var unreadable: SettingsError {
        .invalid("Not a valid Tessera settings file, or one from a newer version.")
    }

    /// `repairs` is empty when `data` decoded as it is. Throws `SettingsError.invalid` when `data` is not a JSON
    /// object or a bad value has neither a default nor an item to drop.
    static func decode(_ data: Data) throws -> (settings: TesseraSettings, repairs: [String], repairedJSON: [String: Any]?) {
        let decoder = JSONDecoder()
        if let settings = try? decoder.decode(TesseraSettings.self, from: data) { return (settings, [], nil) }
        guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw unreadable }
        let cached = baseline
        var repairs: [String] = []
        var remainingBytes = 128 * 1024 * 1024
        // Leave a decode after the final allowed mutation, and bound total work on large malformed documents.
        for pass in 0...maxPasses {
            do {
                let bytes = try JSONSerialization.data(withJSONObject: root)
                remainingBytes -= bytes.count
                guard remainingBytes >= 0 else { throw unreadable }
                return (try decoder.decode(TesseraSettings.self, from: bytes), repairs, root)
            } catch let error as DecodingError {
                var mutated = false
                guard pass < maxPasses, let path = failingPath(error),
                      let repair = repair(&root, at: path, defaults: cached.defaults, templates: cached.templates,
                                          mutated: &mutated),
                      mutated
                else { throw unreadable }
                repairs.append(repair)
            } catch {
                throw unreadable
            }
        }
        throw unreadable
    }

    /// More repairs than any real file needs (a hand-edited list of a few hundred bad items still finishes).
    private static let maxPasses = 2_000

    /// The path of the value that failed, including a missing key's own name.
    private static func failingPath(_ error: DecodingError) -> [any CodingKey]? {
        switch error {
        case let .keyNotFound(key, context):
            let path = context.codingPath
            return path.last?.stringValue == key.stringValue ? path : path + [key]
        case let .typeMismatch(_, context), let .valueNotFound(_, context), let .dataCorrupted(context):
            return context.codingPath.isEmpty ? nil : context.codingPath
        @unknown default:
            return nil
        }
    }

    private static func repair(_ root: inout [String: Any], at path: [any CodingKey], defaults: [String: Any],
                               templates: [String: [String: Any]], mutated: inout Bool) -> String? {
        let first = path[0].stringValue
        if (first == "excludedBundleIDs" || first == "autoTileExcludedBundleIDs"), path.count == 2,
           let array = root[first] as? [Any] {
            let valid = array.compactMap { $0 as? String }
            let removed = array.count - valid.count
            guard removed > 0 else { return nil }
            root[first] = valid
            mutated = true
            let list = plainName(path.prefix(1))
            return "Removed \(removed) unreadable \(removed == 1 ? "entry" : "entries") from \(list)."
        }
        if first == "soloLayouts" {
            // Every field defaults when absent. Drop only the unreadable rectangle or exception
            // inside a collection, preserving the display's other apps and preferences.
            let field = path.dropFirst(2).first?.stringValue
            let depth = field == "apps" || field == "keepApps" ? 4 : 3
            root = set(root, at: path.prefix(depth), to: nil, mutated: &mutated) as? [String: Any] ?? root
            if field == "apps" { return "Removed an unreadable single-window app frame." }
            if field == "keepApps" { return "Removed an unreadable single-window exception." }
            if field == "custom" { return "Removed an unreadable custom single-window frame." }
            return "Removed an unreadable single-window setting."
        }
        if first == "namedLayouts", path.count > 3, path[2].stringValue == "places" {
            root = set(root, at: path.prefix(4), to: nil, mutated: &mutated) as? [String: Any] ?? root
            return "Removed an unreadable window place from \(describe("named layout", value(at: path.prefix(2), in: root)))."
        }
        if let item = items[first], path.count >= 2 {
            let element = path.prefix(2)
            let inner = path.dropFirst(2)
            let name = describe(item, value(at: element, in: root))
            if !inner.isEmpty {
                if let optionals = optionalItemPaths[first],
                   let key = dottedKey(inner), optionals.contains(key) {
                    root = set(root, at: path[...], to: nil, mutated: &mutated) as? [String: Any] ?? root
                    return "Reset \(plainName(inner, item: first)) in \(name) to its default."
                }
                if let fallback = value(at: inner, in: templates[first] ?? [:]) {
                    root = set(root, at: path[...], to: fallback, mutated: &mutated) as? [String: Any] ?? root
                    return "Reset \(plainName(inner, item: first)) in \(name) to its default."
                }
            }
            root = set(root, at: element, to: nil, mutated: &mutated) as? [String: Any] ?? root
            return "Removed \(name), which this version can’t read."
        }
        if let key = dottedKey(path[...]), optionalRootPaths.contains(key) {
            root = set(root, at: path[...], to: nil, mutated: &mutated) as? [String: Any] ?? root
            return "Reset \(plainName(path[...])) to its default."
        }
        if let fallback = value(at: path[...], in: defaults) {
            root = set(root, at: path[...], to: fallback, mutated: &mutated) as? [String: Any] ?? root
            return "Reset \(plainName(path[...])) to its default."
        }
        // A list element with no default at its index (a ninth wedge, a stray keycode) leaves its list; the
        // list's own repair (`SettingsValidation.repair`) then deals with the count.
        guard let index = path.indices.last(where: { value(at: path.prefix($0), in: root) is [Any] }) else { return nil }
        root = set(root, at: path.prefix(index + 1), to: nil, mutated: &mutated) as? [String: Any] ?? root
        return "Removed an unreadable entry from \(plainName(path.prefix(index)))."
    }

    private static func dottedKey(_ path: ArraySlice<any CodingKey>) -> String? {
        guard !path.isEmpty, path.allSatisfy({ $0.intValue == nil }) else { return nil }
        return path.map(\.stringValue).joined(separator: ".")
    }

    private static func describe(_ item: String, _ element: Any?) -> String {
        let object = element as? [String: Any]
        let label = item == "named layout" ? object?["name"] : object?["id"] ?? object?["name"]
        if let name = (label ?? element) as? String, !name.isEmpty {
            return "the \(item) “\(name)”"
        }
        return ("aeiou".contains(item.first ?? "x") ? "an " : "a ") + item
    }

    /// What the Settings window calls the value at `path` (see `SettingNames`); list positions are left out.
    private static func plainName(_ path: ArraySlice<any CodingKey>, item: String? = nil) -> String {
        SettingNames.name(for: path.filter { $0.intValue == nil }.map(\.stringValue), inItem: item)
    }

    private static func encodeJSONObject(_ value: some Encodable) -> [String: Any] {
        guard let bytes = try? JSONEncoder().encode(value),
              let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any]
        else { return [:] }
        return object
    }

    /// Follows `path` through objects and arrays. A map key that looks like a number is still looked up by name.
    private static func value(at path: ArraySlice<any CodingKey>, in node: Any) -> Any? {
        guard let key = path.first else { return node }
        if let array = node as? [Any] {
            guard let i = key.intValue, array.indices.contains(i) else { return nil }
            return value(at: path.dropFirst(), in: array[i])
        }
        guard let child = (node as? [String: Any])?[key.stringValue] else { return nil }
        return value(at: path.dropFirst(), in: child)
    }

    /// `node` with the value at `path` replaced, or removed when `new` is nil (an array element is taken out).
    /// Sets `mutated` to true only when an entry was actually added, removed, or changed.
    private static func set(_ node: Any, at path: ArraySlice<any CodingKey>, to new: Any?,
                            mutated: inout Bool) -> Any {
        guard let key = path.first else { return new ?? NSNull() }
        let rest = path.dropFirst()
        if var array = node as? [Any], let i = key.intValue, array.indices.contains(i) {
            if rest.isEmpty {
                if let new {
                    if !jsonValuesEqual(array[i], new) {
                        array[i] = new
                        mutated = true
                    }
                } else {
                    array.remove(at: i)
                    mutated = true
                }
            } else {
                array[i] = set(array[i], at: rest, to: new, mutated: &mutated)
            }
            return array
        }
        guard var object = node as? [String: Any] else { return node }
        if rest.isEmpty {
            if let new {
                if let existing = object[key.stringValue] {
                    if !jsonValuesEqual(existing, new) {
                        object[key.stringValue] = new
                        mutated = true
                    }
                } else {
                    object[key.stringValue] = new
                    mutated = true
                }
            } else if object.removeValue(forKey: key.stringValue) != nil {
                mutated = true
            }
        } else if let child = object[key.stringValue] {
            object[key.stringValue] = set(child, at: rest, to: new, mutated: &mutated)
        }
        return object
    }

    /// Compares two JSON values while keeping booleans distinct from numeric 0/1 (`NSNumber.isEqual` equates them).
    private static func jsonValuesEqual(_ lhs: Any, _ rhs: Any) -> Bool {
        if let a = lhs as? NSNumber, let b = rhs as? NSNumber {
            if (CFGetTypeID(a) == CFBooleanGetTypeID()) != (CFGetTypeID(b) == CFBooleanGetTypeID()) {
                return false
            }
            return a.isEqual(b)
        }
        if let a = lhs as? NSObject, let b = rhs as? NSObject {
            return a.isEqual(b)
        }
        return false
    }
}
