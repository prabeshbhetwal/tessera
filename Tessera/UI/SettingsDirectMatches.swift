import Foundation
import TesseraCore

/// Exact destinations and configured actions take precedence over fuzzy catalogue matches.
/// Dynamic names stay local, outside the assistant catalogue.
@MainActor
enum SettingsDirectMatches {
    static func results(for query: String, settings: TesseraSettings) -> [SettingsEntry] {
        guard !query.isEmpty else { return [] }
        if let pane = SettingsPane.allCases.first(where: { $0.title.localizedCaseInsensitiveCompare(query) == .orderedSame }) {
            return [SettingsEntry(pane.key, "", "Open \(pane.title)", anchor: nil)]
        }
        let action = query.trimmingCharacters(in: .punctuationCharacters)
        if action.localizedCaseInsensitiveCompare("Check for Updates") == .orderedSame {
            return SettingsCatalog.entries.filter { $0.id == "updates/Check Now" }
        }
        let term = query.lowercased().replacingOccurrences(of: "maximize", with: "maximise")
        guard term.count >= 3 else { return [] }
        let matches = settings.hotkeys.compactMap { item -> SettingsEntry? in
            let name = item.command.summary
            guard name.lowercased().hasPrefix(term) else { return nil }
            return SettingsEntry("shortcuts", item.command.hotkeyGroup.rawValue, name,
                                 anchor: SettingsNavigation.shortcutAnchor(item.id))
        }
        return Array(matches.sorted { $0.title.count < $1.title.count }.prefix(8))
    }

    static func availability(_ entry: SettingsEntry, settings: TesseraSettings) -> String? {
        switch entry.id {
        case "motion/Show Tips Again" where settings.help.seenMoments.isEmpty: "No tips shown yet"
        case "splits/Forget All…" where settings.learnedSplits.isEmpty: "No learned splits"
        case "shortcuts/Add Shortcut" where !settings.hotkeysEnabled: "Enable global shortcuts first"
        default: nil
        }
    }
}
