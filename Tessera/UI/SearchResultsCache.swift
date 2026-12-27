import TesseraCore

/// The search panel's results, groups and order, worked out once per query, model picks and shortcut list.
/// Cached for the panel's lifetime; reads do not publish SwiftUI changes during layout.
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
        var ordered: [SettingsEntry] = []
        var truncated = false
    }

    private struct Key: Equatable {
        let query: String
        let suggestions: [SettingsEntry]
        let hotkeys: [HotkeyBinding]
    }

    private static let displayLimit = 20
    private var key: Key?
    private var cached = Snapshot()
    private var catalogueQuery: String?
    private var catalogue: [SettingsEntry] = []
    private var truncated = false

    func snapshot(query: String, suggestions: [SettingsEntry], hotkeys: [HotkeyBinding]) -> Snapshot {
        let next = Key(query: query, suggestions: suggestions, hotkeys: hotkeys)
        guard next != key else { return cached }
        if catalogueQuery != query {
            catalogueQuery = query
            let supportsAI = SettingsAssistant.supportsOS
            let raw = SettingsSearch.results(for: query, limit: Self.displayLimit + 1)
                .filter { supportsAI || $0.id != "general/Apple Intelligence search" }
            truncated = raw.count > Self.displayLimit
            catalogue = Array(raw.prefix(Self.displayLimit))
        }
        var result = Snapshot(truncated: truncated)
        result.direct = SettingsDirectMatches.results(for: query, hotkeys: hotkeys)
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
}

struct ResultGroup: Identifiable {
    let pane: String
    var entries: [SettingsEntry]
    var id: String { pane }
}
