import TesseraCore

/// The search panel's results, groups and order, worked out once per query, model picks, shortcut list and display
/// snapshot. Cached for the panel's lifetime; reads do not publish SwiftUI changes during layout.
@MainActor
final class SearchResultsCache {
    struct Snapshot {
        /// Pane names, configured shortcuts and actions, which come before catalogue matches.
        var direct: [SettingsEntry] = []
        /// Direct matches, then catalogue matches.
        var local: [SettingsEntry] = []
        /// Local matches the model didn't already pick, by pane, panes in the order of their best match.
        var groups: [ResultGroup] = []
        /// Every result in the order shown, for ↑ ↓.
        var ordered: [SettingsEntry] = [] {
            didSet { positions = Dictionary(ordered.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first }) }
        }
        /// Each result's place in `ordered`, so focus is found without searching the list.
        private(set) var positions: [String: Int] = [:]
        var truncated = false

        /// The selected result while it is still listed, otherwise the first.
        func focused(_ selection: String?) -> SettingsEntry? {
            if let selection, let i = positions[selection] { return ordered[i] }
            return ordered.first
        }
    }

    /// Everything the local results depend on. A shortcut's name includes its display's name, so a display being
    /// connected, disconnected or renamed (`displayRevision`) changes them too.
    struct Inputs: Equatable {
        let query: String
        let hotkeys: [HotkeyBinding]
        let displayRevision: Int

        @MainActor init(query: String, hotkeys: [HotkeyBinding]) {
            self.query = query
            self.hotkeys = hotkeys
            displayRevision = ScreenNames.revision
        }
    }

    private struct Key: Equatable {
        let inputs: Inputs
        let suggestions: [SettingsEntry]
    }

    static let displayLimit = 20
    /// Shown only on macOS 26 or later, so left out before results are counted.
    private static let assistantEntry = "general/Apple Intelligence search"
    private var key: Key?
    private var cached = Snapshot()
    private var catalogueQuery: String?
    private var catalogue: [SettingsEntry] = []
    private var truncated = false

    func snapshot(_ inputs: Inputs, suggestions: [SettingsEntry]) -> Snapshot {
        let next = Key(inputs: inputs, suggestions: suggestions)
        guard next != key else { return cached }
        let query = inputs.query
        if catalogueQuery != query {
            catalogueQuery = query
            (catalogue, truncated) = Self.catalogue(for: query, supportsAI: SettingsAssistant.supportsOS)
        }
        var result = Snapshot()
        result.truncated = truncated
        result.direct = SettingsDirectMatches.results(for: query, hotkeys: inputs.hotkeys)
        let directIDs = Set(result.direct.map(\.id))
        result.local = result.direct + catalogue.filter { !directIDs.contains($0.id) }
        let picked = Set(suggestions.map(\.id))
        for entry in result.local where !picked.contains(entry.id) {
            if let i = result.groups.firstIndex(where: { $0.pane == entry.pane }) { result.groups[i].entries.append(entry) }
            else { result.groups.append(ResultGroup(pane: entry.pane, entries: [entry])) }
        }
        result.ordered = suggestions + result.groups.flatMap(\.entries)
        key = next
        cached = result
        return result
    }

    /// Catalogue matches up to `displayLimit`, and whether more matched. One spare result stands in for the
    /// assistant's row where it is hidden, so dropping it never hides that the list was cut short.
    static func catalogue(for query: String, supportsAI: Bool) -> (entries: [SettingsEntry], truncated: Bool) {
        let raw = SettingsSearch.results(for: query, limit: displayLimit + (supportsAI ? 1 : 2))
            .filter { supportsAI || $0.id != assistantEntry }
        return (Array(raw.prefix(displayLimit)), raw.count > displayLimit)
    }
}

struct ResultGroup: Identifiable {
    let pane: String
    var entries: [SettingsEntry]
    var id: String { pane }
}
