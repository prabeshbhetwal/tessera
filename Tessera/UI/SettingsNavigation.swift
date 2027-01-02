import AppKit
import SwiftUI
import TesseraCore

/// Which pane is showing, and the title bar's settings search. Owned by `WindowPresenter` so menu items can open
/// a specific pane.
@MainActor @Observable
final class SettingsNavigation {
    var pane: SettingsPane = .general {
        didSet {
            if oldValue != pane {
                inspectedEntry = nil
                shortcutDraft = nil
                newShortcutID = nil
            }
        }
    }
    var inspectedEntry: SettingsEntry?
    private(set) var motionPreviewRequests = 0
    var ringIndex = 2
    var displayKey: String?
    var groupTilingPreviewCount = 3
    var hotkeyID: String?
    var cycleName: String?
    var shortcutDraft: HotkeyBinding?
    /// Keep the newest editor next to Add Shortcut without changing which binding wins a conflict.
    var newShortcutID: String?

    func addShortcut(to model: SettingsModel) {
        guard model.settings.hotkeysEnabled else { return }
        let binding = HotkeyBinding(
            id: UUID().uuidString, hotkey: .none, command: .apply(.action(.maximize), display: .current), enabled: false
        )
        model.settings.hotkeys.append(binding)
        revealShortcut(binding.id)
        newShortcutID = binding.id
    }

    func revealShortcut(_ id: String) {
        pane = .shortcuts
        highlight = "shortcuts/\(Self.shortcutAnchor(id))"
        focusRequest = nil
        reveals += 1
    }

    func saveCycleShortcut(_ hotkey: Hotkey, draftID: String, model: SettingsModel) {
        guard !hotkey.isNone, model.settings.hotkeysEnabled,
              var draft = shortcutDraft, draft.id == draftID,
              model.settings.canRun(draft.command) else { return }
        draft.hotkey = hotkey
        draft.enabled = true
        model.settings.hotkeys.append(draft)
        shortcutDraft = nil
        revealShortcut(draft.id)
        newShortcutID = draft.id
    }

    func inspect(_ anchor: String, in paneKey: String) {
        guard pane.key == paneKey, pane.previews(anchor) else { return }
        let id = "\(paneKey)/\(anchor)"
        guard let entry = Self.inspectorEntries[id] else { return }
        if pane == .motion, !SettingsPane.feedbackAnchors.contains(anchor) { motionPreviewRequests += 1 }
        if inspectedEntry?.id != id { inspectedEntry = entry }
    }

    private static let inspectorEntries = Dictionary(SettingsCatalog.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    /// Id of the row a search result revealed; it is drawn highlighted until cleared.
    var highlight: String?
    /// Bumped on every reveal, so revealing the same row again scrolls to it again.
    private(set) var reveals = 0
    /// Set when the revealed row should also take the keyboard and VoiceOver: a search result does, while a new
    /// shortcut's row puts them in its own recorder.
    private(set) var focusRequest: Int?
    /// Bumped by ⌘F to focus the title bar's search field.
    private(set) var searchFocusRequests = 0
    /// What is typed in the title bar's search field. While it holds text the matching settings drop down under it.
    var query = "" {
        // Stored, and written only when it flips, so views that only care whether a search is open don't
        // re-render on every keystroke.
        didSet {
            let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if searching != isSearching { isSearching = searching }
        }
    }
    /// The results under the search field are showing. Typing opens them; picking one, clicking elsewhere or
    /// clearing the search closes them. Focusing the field, ↓ or Return brings them back while text remains.
    var resultsOpen = false
    /// ↑ ↓ and Return pressed in the search field, for the open results to act on.
    private(set) var searchKey = SearchKey()
    /// The sidebar shows only pane icons. Remembered between launches.
    var compactSidebar = UserDefaults.standard.bool(forKey: "SettingsCompactSidebar") {
        didSet { UserDefaults.standard.set(compactSidebar, forKey: "SettingsCompactSidebar") }
    }
    /// The pane list's width as last dragged; 0 until the sidebar's edge is first dragged. Remembered between launches.
    var sidebarWidth = CGFloat(UserDefaults.standard.double(forKey: "SettingsSidebarWidth")) {
        didSet { UserDefaults.standard.set(Double(sidebarWidth), forKey: "SettingsSidebarWidth") }
    }

    private(set) var isSearching = false
    var showsResults: Bool { resultsOpen && isSearching }

    func focusSearch() { searchFocusRequests += 1 }

    /// ↑ ↓, Return or ⌥Return in the search field: acted on by the open results, or reopens them.
    func pressSearchKey(_ action: SearchKey.Action) {
        if showsResults { searchKey = SearchKey(action: action, serial: searchKey.serial + 1) } else { reopenResults() }
    }

    /// Brings back results folded away by a pick or a click elsewhere, while the search still holds text.
    func reopenResults() {
        if isSearching { resultsOpen = true }
    }

    /// Folds the results away, keeping the search text, and takes the keyboard from the field so a click back
    /// into it reopens them.
    func closeResults() {
        resultsOpen = false
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    /// The Settings window closed: it opens again without the last search, its results or the row it revealed.
    func clearSearch() {
        query = ""
        resultsOpen = false
        highlight = nil
        focusRequest = nil
    }

    static func shortcutAnchor(_ id: String) -> String { "Hotkey \(id)" }

    /// Reveal a cycle's existing recorder or prepare a temporary draft after a deliberate Set Shortcut action.
    func revealCycleShortcut(_ name: String, model: SettingsModel) {
        revealShortcut(for: .cycle(name: name), named: name, model: model)
    }

    /// The same for anything the person has named: a cycle or a layout.
    func revealShortcut(for command: Command, named name: String, model: SettingsModel) {
        guard model.settings.canRun(command) else { return }
        guard model.settings.hotkeysEnabled else {
            if let entry = Self.inspectorEntries["shortcuts/Enable global shortcuts"] { reveal(entry) }
            return
        }
        pane = .shortcuts
        if let existing = CycleShortcutStatus.selection(for: command, in: model.settings).binding {
            revealShortcut(existing.id)
        } else {
            if shortcutDraft?.command != command {
                shortcutDraft = HotkeyBinding(id: UUID().uuidString, hotkey: .none, command: command, enabled: false)
            }
            if let draft = shortcutDraft { revealShortcut(draft.id) }
        }
        AccessibilityNotification.Announcement("Shortcut for \(name), \(pane.title)").post()
    }

    /// Opens the entry's pane and asks the pane to scroll to its row and highlight it.
    func reveal(_ entry: SettingsEntry) {
        if let target = SettingsPane(key: entry.pane) { pane = target }
        if entry.pane == SettingsPane.displays.key { displayKey = nil }
        if let anchor = entry.anchor { inspect(anchor, in: entry.pane) }
        highlight = entry.anchor.map { "\(entry.pane)/\($0)" }
        reveals += 1
        focusRequest = reveals
        // The highlight is visual; VoiceOver hears where it went.
        AccessibilityNotification.Announcement("\(entry.title), \(pane.title)").post()
    }
}

private extension TesseraSettings {
    /// The cycle or layout a shortcut names is still there.
    func canRun(_ command: Command) -> Bool {
        switch command {
        case .cycle(let name): cycles.contains { $0.name == name }
        case .applyLayout(let name): namedLayout(name) != nil
        default: false
        }
    }
}

/// One key press in the search field; `serial` makes pressing the same key twice a change.
struct SearchKey: Equatable {
    enum Action: Equatable {
        /// ↑ is −1, ↓ is 1.
        case move(Int)
        /// Return: open the selected result.
        case open
        /// ⌥Return: flip the selected result's switch.
        case flip
    }

    var action = Action.open
    var serial = 0
}
