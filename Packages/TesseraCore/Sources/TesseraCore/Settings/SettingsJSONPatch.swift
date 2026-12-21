import Foundation

/// Applies the typed repair's changes to the original document, keeping keys this build does not know.
enum SettingsJSONPatch {
    struct PreHelpUpgrade {
        let migratedData: Data
        let repairedJSON: [String: Any]?
        let before: TesseraSettings
        let retainedArrayIndices: [String: [Int]]
    }

    static func upgrade(_ upgrade: PreHelpUpgrade, settings: TesseraSettings) throws -> Data {
        let raw = try upgrade.repairedJSON ?? object(upgrade.migratedData)
        let encoder = JSONEncoder()
        var before = try object(encoder.encode(upgrade.before))
        var source = raw
        for (key, indices) in upgrade.retainedArrayIndices {
            guard let typed = before[key] as? [Any], let original = source[key] as? [Any],
                  original.count == typed.count, indices.allSatisfy(typed.indices.contains) else {
                throw SettingsError.invalid("Couldn’t prepare upgraded settings file.")
            }
            before[key] = indices.map { typed[$0] }
            source[key] = indices.map { original[$0] }
        }
        let after = try object(encoder.encode(settings))
        let result = patch(source, before: before, after: after)
        let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        guard try JSONDecoder().decode(TesseraSettings.self, from: data) == settings else {
            throw SettingsError.invalid("Couldn’t verify upgraded settings file.")
        }
        return data
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SettingsError.invalid("Couldn’t prepare upgraded settings file.")
        }
        return root
    }

    private static func patch(_ raw: Any?, before: Any?, after: Any) -> Any {
        if let prior = before as? [String: Any], let next = after as? [String: Any] {
            var source = raw as? [String: Any] ?? prior
            for key in prior.keys where next[key] == nil { source[key] = nil }
            for (key, value) in next {
                source[key] = patch(source[key], before: prior[key], after: value)
            }
            return source
        }
        if let prior = before as? [Any], let next = after as? [Any],
           let source = raw as? [Any], source.count == prior.count, next.count >= prior.count,
           // Object arrays retain their order. Scalar collections (some are Sets) can be replaced wholesale.
           prior.allSatisfy({ $0 is [String: Any] }), next.allSatisfy({ $0 is [String: Any] }) {
            return prior.indices.map { patch(source[$0], before: prior[$0], after: next[$0]) }
                + Array(next.dropFirst(prior.count))
        }
        if let prior = before as? NSObject, let next = after as? NSObject, prior.isEqual(next) {
            return raw ?? after
        }
        return after
    }
}
