import Foundation

/// A snapshot of where windows were, saved under a name such as Writing or Coding.
public struct NamedLayout: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Front-most window first.
    public var places: [WindowPlace]

    public static let capacity = 50
    public static let placeCapacity = 100
    public static let nameLimit = 60

    public init(id: String = UUID().uuidString, name: String, places: [WindowPlace]) {
        self.id = id
        self.name = name
        self.places = places
    }

    /// The name as it is stored: one line, no spaces around it, not endless. Empty when nothing is left.
    public static func cleaned(_ name: String) -> String {
        let line = name.components(separatedBy: .newlines).joined(separator: " ")
        return String(line.trimmingCharacters(in: .whitespaces).prefix(nameLimit)).trimmingCharacters(in: .whitespaces)
    }

    /// What makes two names the same: "coding" and "Coding" can't both be layouts.
    static func key(_ name: String) -> String { name.folding(options: .caseInsensitive, locale: nil) }

    /// "Writing", or "Writing, 1 of its 2 displays" for a picture that shows only its first display.
    public var sampleCaption: String {
        let count = Set(places.map(\.display)).count
        return count > 1 ? "\(name), 1 of its \(count) displays" : name
    }

    /// "4 windows"
    public var windowCount: String { places.count == 1 ? "1 window" : "\(places.count) windows" }
}

public extension TesseraSettings {
    /// Exact name first, then ignoring case, as cycles are found.
    func namedLayout(_ name: String) -> NamedLayout? { layoutIndex(name).map { namedLayouts[$0] } }

    internal func layoutIndex(_ name: String) -> Int? {
        let key = NamedLayout.key(name)
        return namedLayouts.firstIndex { $0.name == name } ?? namedLayouts.firstIndex { NamedLayout.key($0.name) == key }
    }

    /// The shortcuts that can do something. One for a layout that isn't there would only take its keys from other apps.
    var usableHotkeys: [HotkeyBinding] {
        hotkeys.filter {
            guard case .applyLayout(let name) = $0.command else { return true }
            return layoutIndex(name) != nil
        }
    }

    /// Why `name` can't be used for a layout, or nil when it can. `id` is the layout being renamed.
    func layoutNameProblem(_ name: String, renaming id: String? = nil) -> String? {
        let name = NamedLayout.cleaned(name)
        if name.isEmpty { return "Type a name for the layout." }
        if let taken = namedLayout(name), taken.id != id { return "There’s already a layout called “\(taken.name)”." }
        if id == nil, namedLayouts.count >= NamedLayout.capacity {
            return "You have \(NamedLayout.capacity) layouts, the most Tessera keeps. Delete one first."
        }
        return nil
    }

    /// Adds a layout, or updates the one with this name to `places`.
    mutating func saveLayout(_ name: String, places: [WindowPlace]) {
        let cleaned = NamedLayout.cleaned(name)
        let places = Array(places.prefix(NamedLayout.placeCapacity))
        if let index = namedLayouts.firstIndex(where: { $0.id == namedLayout(cleaned)?.id }) {
            namedLayouts[index].places = places
        } else if layoutNameProblem(cleaned) == nil {
            namedLayouts.append(NamedLayout(name: cleaned, places: places))
        }
    }

    /// Shortcuts name their layout, so they follow a new name.
    mutating func renameLayout(_ id: String, to newName: String) {
        guard layoutNameProblem(newName, renaming: id) == nil,
              let index = namedLayouts.firstIndex(where: { $0.id == id }) else { return }
        let bindings = layoutBindings(id)
        namedLayouts[index].name = NamedLayout.cleaned(newName)
        for binding in bindings { hotkeys[binding].command = .applyLayout(name: namedLayouts[index].name) }
    }

    /// Removes the layout and the shortcuts that would have applied it.
    mutating func deleteLayout(_ id: String) {
        let removed = Set(layoutBindings(id).map { hotkeys[$0].id })
        hotkeys.removeAll { removed.contains($0.id) }
        namedLayouts.removeAll { $0.id == id }
    }

    /// Indices of the shortcuts that apply this layout.
    func layoutBindings(_ id: String) -> [Int] {
        hotkeys.indices.filter {
            guard case .applyLayout(let name) = hotkeys[$0].command else { return false }
            return namedLayout(name)?.id == id
        }
    }
}
