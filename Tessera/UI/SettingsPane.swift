import SwiftUI

/// Settings destinations. The sidebar groups determine their visible order.
/// `overlay` is shown as "Appearance"; its key stays `overlay` so search anchors and saved links keep working.
enum SettingsPane: CaseIterable, Hashable {
    case general, automation, ring, shortcuts, cycles, displays, splits, excludedApps, overlay, preview, motion, feedback, updates, about

    /// Case name, the pane key `SettingsCatalog` uses.
    var key: String { "\(self)" }

    /// Reserve space for an example only when the pane edits something a person can see.
    var hasLivePreview: Bool {
        switch self {
        case .ring, .cycles, .displays, .splits, .overlay, .preview, .motion, .feedback: true
        case .general, .automation, .shortcuts, .excludedApps, .updates, .about: false
        }
    }

    /// Administrative controls in a visual pane leave the current example in place.
    func previews(_ anchor: String) -> Bool {
        guard hasLivePreview, anchor != "Restore Defaults" else { return false }
        switch (self, anchor) {
        case (.ring, "Chord"), (.ring, "Scroll while holding to change the column count"),
             (.overlay, "Save theme"), (.overlay, "Show on Screen"), (.overlay, "Show the hint again"),
             (.splits, "Forget All…"), (.splits, "Make room on"), (.splits, "Wait before tiling a new app"),
             (.feedback, "Announce the selection with VoiceOver"), (.feedback, "Show Tips Again"),
             (.feedback, "Preview Shortcut"):
            return false
        default:
            return true
        }
    }

    init?(key: String) {
        guard let pane = Self.allCases.first(where: { $0.key == key }) else { return nil }
        self = pane
    }

    /// Keep established shortcuts stable when adding or rearranging destinations.
    var shortcutKey: Character? {
        switch self {
        case .general: "1"
        case .ring: "2"
        case .shortcuts: "3"
        case .cycles: "4"
        case .excludedApps: "5"
        case .displays: "6"
        case .splits: "7"
        case .overlay: "8"
        case .motion: "9"
        case .updates, .automation, .preview, .feedback: nil
        case .about: "0"
        }
    }

    var title: String {
        switch self {
        case .general: "General"
        case .automation: "Automation & Data"
        case .preview: "Window Preview"
        case .feedback: "Feedback"
        case .updates: "Updates"
        case .excludedApps: "Excluded Apps"
        case .shortcuts: "Shortcuts"
        case .cycles: "Cycles"
        case .splits: "Splits"
        case .displays: "Displays"
        case .ring: "Ring"
        case .overlay: "Appearance"
        case .motion: "Motion"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .automation: "terminal"
        case .preview: "rectangle.dashed"
        case .feedback: "text.bubble"
        case .updates: "arrow.down.circle.fill"
        case .excludedApps: "hand.raised.fill"
        case .shortcuts: "command"
        case .cycles: "arrow.triangle.2.circlepath"
        case .splits: "rectangle.split.3x1"
        case .displays: "display"
        case .ring: "smallcircle.filled.circle"
        case .overlay: "circle.lefthalf.filled"
        case .motion: "hare.fill"
        case .about: "info"
        }
    }

    var tint: Color {
        switch self {
        case .general: .gray
        case .automation: .brown
        case .preview: .indigo
        case .feedback: .orange
        case .updates: .cyan
        case .excludedApps: .red
        case .shortcuts: .orange
        case .cycles: .green
        case .splits: .purple
        case .displays: .blue
        case .ring: .indigo
        case .overlay: .teal
        case .motion: .mint
        case .about: .pink
        }
    }

    /// One short line under the pane title (at most 8 words): what the pane is for, in plain words.
    var blurb: String {
        switch self {
        case .general: "Startup, settings search and the menu bar."
        case .automation: "Command-line tools, URL links and settings backups."
        case .preview: "Window previews, labels and surrounding windows."
        case .feedback: "Messages, tips and spoken feedback."
        case .updates: "Get new versions of Tessera."
        case .excludedApps: "Apps where Tessera stays out of the way."
        case .shortcuts: "Keyboard shortcuts for every action."
        case .cycles: "One shortcut that steps through several layouts."
        case .splits: "Window layouts Tessera remembers for your apps."
        case .displays: "Columns and spacing for each screen."
        case .ring: "How you open the ring and pick layouts."
        case .overlay: "Window appearance, Ring styling and theme colours."
        case .motion: "Ring selection, preview transitions and window movement."
        case .about: ""
        }
    }
}

/// Sidebar groups, ordered by task.
enum SettingsGroup: CaseIterable {
    case app, controls, windows, look, info

    var title: String? {
        switch self {
        case .app: "App"
        case .info: "Tessera"
        case .controls: "Controls"
        case .windows: "Windows"
        case .look: "Presentation"
        }
    }

    var panes: [SettingsPane] {
        switch self {
        case .app: [.general, .automation]
        case .controls: [.ring, .shortcuts, .cycles]
        case .windows: [.displays, .splits, .excludedApps]
        case .look: [.overlay, .preview, .motion, .feedback]
        case .info: [.updates, .about]
        }
    }
}
