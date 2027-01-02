import Foundation

extension SettingsValidation {
    static func validateLayouts(_ layouts: [NamedLayout]) throws {
        func require(_ condition: Bool, _ message: String) throws {
            if !condition { throw SettingsError.invalid(message) }
        }
        try require(layouts.count <= NamedLayout.capacity, "Too many named layouts (at most \(NamedLayout.capacity)).")
        try require(layouts.allSatisfy { !$0.id.isEmpty }, "Every named layout needs an identifier.")
        try require(Set(layouts.map(\.id)).count == layouts.count, "Two named layouts share the same identifier.")
        try require(Set(layouts.map { NamedLayout.key($0.name) }).count == layouts.count,
                    "Each named layout needs a unique name. Capital letters don’t make a name different.")
        for layout in layouts {
            try require(!layout.name.isEmpty && layout.name == NamedLayout.cleaned(layout.name),
                        "Every named layout needs a name of up to \(NamedLayout.nameLimit) characters.")
            try require(layout.places.count <= NamedLayout.placeCapacity,
                        "The layout “\(layout.name)” has too many windows (at most \(NamedLayout.placeCapacity)).")
            try require(layout.places.allSatisfy(\.isUsable), "The layout “\(layout.name)” has an invalid window place.")
        }
    }

    /// Names, identifiers and places that can't be used. A layout keeps every window that still makes sense.
    static func repairLayouts(_ s: inout TesseraSettings, repairs: inout [String],
                              retainedArrayIndices: inout [String: [Int]]) {
        if s.namedLayouts.count > NamedLayout.capacity {
            repairs.append("Only the first \(NamedLayout.capacity) named layouts were kept.")
            retainedArrayIndices["namedLayouts"] = Array(0..<NamedLayout.capacity)
            s.namedLayouts = Array(s.namedLayouts.prefix(NamedLayout.capacity))
        }
        // Which layout each shortcut means now, so it still means that one under a new name.
        let shortcuts = s.hotkeys.indices.compactMap { binding -> (binding: Int, layout: Int)? in
            guard case .applyLayout(let name) = s.hotkeys[binding].command else { return nil }
            return s.layoutIndex(name).map { (binding, $0) }
        }
        var ids = Set<String>()
        var names = Set(s.namedLayouts.map { NamedLayout.key($0.name) })
        var seen = Set<String>()
        for index in s.namedLayouts.indices {
            var layout = s.namedLayouts[index]
            if layout.id.isEmpty || !ids.insert(layout.id).inserted {
                layout.id = UUID().uuidString
                ids.insert(layout.id)
                repairs.append("Gave the layout “\(layout.name)” its own identifier.")
            }
            let old = layout.name
            let cleaned = NamedLayout.cleaned(old)
            let base = cleaned.isEmpty ? "Untitled" : cleaned
            layout.name = base
            if (base != old && names.contains(NamedLayout.key(base))) || seen.contains(NamedLayout.key(base)) {
                var suffix = 2
                repeat {
                    layout.name = String(base.prefix(NamedLayout.nameLimit - 4)) + " \(suffix)"
                    suffix += 1
                } while names.contains(NamedLayout.key(layout.name))
            }
            names.insert(NamedLayout.key(layout.name))
            seen.insert(NamedLayout.key(layout.name))
            if layout.name != old {
                repairs.append("A layout called “\(old)” is now called “\(layout.name)”.")
                for shortcut in shortcuts where shortcut.layout == index {
                    s.hotkeys[shortcut.binding].command = .applyLayout(name: layout.name)
                }
            }
            let places = Array(layout.places.filter(\.isUsable).prefix(NamedLayout.placeCapacity))
            if places.count < layout.places.count {
                let removed = layout.places.count - places.count
                repairs.append("Removed \(removed) unusable window \(removed == 1 ? "place" : "places") from the layout “\(layout.name)”.")
                layout.places = places
            }
            s.namedLayouts[index] = layout
        }
    }
}
