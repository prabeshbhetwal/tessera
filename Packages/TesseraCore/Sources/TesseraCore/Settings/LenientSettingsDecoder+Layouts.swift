import Foundation

extension LenientSettingsDecoder {
    /// Every named layout and window place that can be read, in one go: one layout with thousands of damaged places
    /// mustn't use up the repairs the rest of the file may need. `nil` when all of them can be read.
    static func readableLayouts(_ layouts: [Any]) -> (layouts: [Any], repair: String)? {
        var kept: [Any] = [], dropped: [Any] = [], damaged: [Any] = []
        var lostPlaces = 0
        for element in layouts {
            guard var layout = element as? [String: Any] else {
                dropped.append(element)
                continue
            }
            var lost = 0
            if let places = layout["places"] as? [Any] {
                let good = places.filter { reads(WindowPlace.self, $0) }
                lost = places.count - good.count
                if lost > 0 { layout["places"] = good }
            }
            guard reads(NamedLayout.self, layout) else {
                dropped.append(element)
                continue
            }
            kept.append(layout)
            lostPlaces += lost
            if lost > 0 { damaged.append(element) }
        }
        var repairs: [String] = []
        if lostPlaces > 0 {
            let places = lostPlaces == 1 ? "an unreadable window place" : "\(lostPlaces) unreadable window places"
            repairs.append("Removed \(places) from \(names(damaged)).")
        }
        if !dropped.isEmpty { repairs.append("Removed \(names(dropped)), which this version can’t read.") }
        return repairs.isEmpty ? nil : (kept, repairs.joined(separator: " "))
    }

    private static func names(_ layouts: [Any]) -> String {
        layouts.count == 1 ? describe("named layout", layouts[0]) : "\(layouts.count) named layouts"
    }

    private static func reads<Value: Decodable>(_ type: Value.Type, _ element: Any) -> Bool {
        guard JSONSerialization.isValidJSONObject(element),
              let bytes = try? JSONSerialization.data(withJSONObject: element) else { return false }
        return (try? JSONDecoder().decode(type, from: bytes)) != nil
    }
}
