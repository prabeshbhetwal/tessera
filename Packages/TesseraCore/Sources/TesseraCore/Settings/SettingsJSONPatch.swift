import Foundation

/// Applies typed changes to the source document, keeping fields this build does not know.
enum SettingsJSONPatch {
    static func applying(_ settings: TesseraSettings, to data: Data, before: TesseraSettings,
                         repairing: Bool = false, retainedArrayIndices: [String: [Int]] = [:]) throws -> Data {
        let encoder = JSONEncoder()
        var source = try object(data)
        var prior = try object(encoder.encode(before))
        for (key, indices) in retainedArrayIndices {
            guard let typed = prior[key] as? [Any], let original = source[key] as? [Any],
                  original.count == typed.count, indices.allSatisfy(typed.indices.contains) else {
                throw SettingsError.invalid("Couldn’t prepare the settings file.")
            }
            prior[key] = indices.map { typed[$0] }
            source[key] = indices.map { original[$0] }
        }
        let after = try object(encoder.encode(settings))
        let result = try patch(source, before: prior, after: after, key: nil, repairing: repairing)
        let bytes = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        guard try JSONDecoder().decode(TesseraSettings.self, from: bytes) == settings else {
            throw SettingsError.invalid("Couldn’t verify the settings file.")
        }
        return bytes
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SettingsError.invalid("Couldn’t prepare the settings file.")
        }
        return root
    }

    private static func patch(_ raw: Any?, before: Any?, after: Any, key: String?, repairing: Bool) throws -> Any {
        if let prior = before as? [String: Any], let next = after as? [String: Any] {
            var source = raw as? [String: Any] ?? prior
            for key in prior.keys where next[key] == nil { source[key] = nil }
            for (key, value) in next {
                source[key] = try patch(source[key], before: prior[key], after: value, key: key, repairing: repairing)
            }
            return source
        }
        if let prior = before as? [[String: Any]], let next = after as? [[String: Any]],
           let source = raw as? [Any], source.count == prior.count {
            if NSArray(array: prior).isEqual(to: next) { return source }
            let matches: [Int?]
            if repairing, next.count >= prior.count {
                // Semantic repairs edit in place, after any removed entries have been filtered above.
                matches = next.indices.map { prior.indices.contains($0) ? $0 : nil }
            } else {
                matches = try matchEntries(prior, next, key: key)
            }
            return try zip(next, matches).map { value, match -> Any in
                guard let match else { return value }
                return try patch(source[match], before: prior[match], after: value, key: nil, repairing: repairing)
            }
        }
        if let prior = before as? NSObject, let next = after as? NSObject, prior.isEqual(next) {
            return raw ?? after
        }
        return after
    }

    /// Stable keys can follow an edited entry. Unkeyed entries must match exactly and uniquely.
    /// An ambiguous match could attach a deleted entry's fields to a different entry.
    private static func matchEntries(_ prior: [[String: Any]], _ next: [[String: Any]], key: String?) throws -> [Int?] {
        let field: String? = switch key {
        case "hotkeys": "id"
        case "cycles", "customThemes": "name"
        case "learnedSplits": "key"
        case "slots": "bundleID"
        default: nil
        }
        func fingerprints(_ values: [[String: Any]], field: String?) throws -> [Data?] {
            try values.map { value in
                let identity: Any
                if let field {
                    guard let property = value[field] else { return nil }
                    identity = property
                } else {
                    identity = value
                }
                return try JSONSerialization.data(withJSONObject: identity, options: [.fragmentsAllowed, .sortedKeys])
            }
        }
        func uniqueMatches(by field: String?) throws -> [Int?] {
            let oldKeys = try fingerprints(prior, field: field)
            let newKeys = try fingerprints(next, field: field)
            let oldGroups = Dictionary(grouping: prior.indices, by: { oldKeys[$0] })
            let newGroups = Dictionary(grouping: next.indices, by: { newKeys[$0] })
            return newKeys.map { key in
                guard let key, newGroups[key]?.count == 1, let candidates = oldGroups[key], candidates.count == 1 else {
                    return nil
                }
                return candidates.first
            }
        }
        let matches = try uniqueMatches(by: field)
        if key == "cycles" { return followingRenames(matches, prior, next) }
        guard field != nil, matches.contains(nil) else { return matches }
        return try zip(matches, uniqueMatches(by: nil)).map { $0 ?? $1 }
    }

    /// A cycle has only its name to go by, so a renamed one is recognised as `SettingsModel.updateCycles` does it for
    /// shortcuts: its steps and display are the same. Anything less could be one cycle deleted and another added.
    private static func followingRenames(_ named: [Int?], _ prior: [[String: Any]], _ next: [[String: Any]]) -> [Int?] {
        func contents(_ cycle: [String: Any]) -> NSDictionary { cycle.filter { $0.key != "name" } as NSDictionary }
        let old = prior.map(contents), new = next.map(contents)
        /// The entry of `olds` with the same contents as `entry`, when no other entry on either side has them.
        func twin(of entry: Int, among olds: [Int], and news: [Int]) -> Int? {
            let same = olds.filter { old[$0] == new[entry] }
            return same.count == 1 && news.filter { new[$0] == new[entry] }.count == 1 ? same[0] : nil
        }
        let twins = next.indices.map { twin(of: $0, among: Array(prior.indices), and: Array(next.indices)) }
        // Two renames can pass a name on. It then belongs to another cycle, and both cycles have a clear twin.
        let matches = zip(named, twins).map { match, twin in
            match != nil && twin != nil && twin != match && twins.contains(match) ? nil : match
        }
        let olds = prior.indices.filter { !matches.contains($0) }, news = next.indices.filter { matches[$0] == nil }
        return next.indices.map { matches[$0] ?? twin(of: $0, among: olds, and: news) }
    }
}
