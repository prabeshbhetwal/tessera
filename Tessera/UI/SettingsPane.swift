import SwiftUI

/// Settings destinations. The sidebar groups determine their visible order.
/// `overlay` is shown as "Appearance" and `automation` as "Advanced"; their keys stay stable so search anchors
/// and saved links keep working. `about` is opened from the sidebar's brand footer, ⌘0 and the menu bar.
enum SettingsPane: CaseIterable, Hashable {
    case general, ring, shortcuts, cycles, displays, splits, excludedApps, overlay, preview, motion, updates, automation, about

    /// Case name, the pane key `SettingsCatalog` uses.
    var key: String { "\(self)" }

    /// Reserve space for an example only when the pane edits something a person can see.
    var hasLivePreview: Bool {
        switch self {
        case .ring, .cycles, .displays, .splits, .overlay, .preview, .motion: true
        case .general, .shortcuts, .excludedApps, .updates, .automation, .about: false
        }
    }

    /// Feedback anchors inside `Motion & Feedback` drive `SettingsFeedbackEffect` instead of `MotionDemo`.
    static let feedbackAnchors: Set<String> = [
        "Show messages", "Position", "Stays for", "Show tips on their own", "Dim the screen behind tips",
    ]

    /// Administrative controls in a visual pane leave the current example in place.
    func previews(_ anchor: String) -> Bool {
        guard hasLivePreview, anchor != "Restore Defaults" else { return false }
        switch (self, anchor) {
        case (.ring, "Chord"), (.ring, "Scroll while holding to change the column count"),
             (.overlay, "Save theme"), (.overlay, "Show on Screen"), (.overlay, "Show the hint again"),
             (.splits, "Forget All…"), (.splits, "Save Current Arrangement…"), (.splits, "Forget Remembered Desks…"),
             (.preview, "Screen Recording"),
             (.motion, "Announce the selection with VoiceOver"), (.motion, "Show Tips Again"),
             (.motion, "Preview Shortcut"):
            return false
        default:
            return true
        }
    }

    init?(key: String) {
        guard let pane = Self.allCases.first(where: { $0.key == key }) else { return nil }
        self = pane
    }

    /// Sidebar keyboard shortcuts aligned with visible top-to-bottom pane order.
    var shortcutKey: Character? {
        switch self {
        case .general: "1"
        case .ring: "2"
        case .shortcuts: "3"
        case .cycles: "4"
        case .displays: "5"
        case .splits: "6"
        case .excludedApps: "7"
        case .overlay: "8"
        case .motion: "9"
        case .updates, .automation, .preview: nil
        case .about: "0"
        }
    }

    var title: String {
        switch self {
        case .general: "General"
        case .automation: "Advanced"
        case .preview: "Window Preview"
        case .updates: "Updates"
        case .excludedApps: "Excluded Apps"
        case .shortcuts: "Shortcuts"
        case .cycles: "Cycles"
        case .splits: "Splits"
        case .displays: "Displays"
        case .ring: "Ring"
        case .overlay: "Appearance"
        case .motion: "Motion & Feedback"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .automation: "terminal"
        case .preview: "rectangle.dashed"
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
        case .updates: "Get new versions of Tessera."
        case .excludedApps: "Apps where Tessera stays out of the way."
        case .shortcuts: "Keyboard shortcuts for every action."
        case .cycles: "One shortcut that steps through several layouts."
        case .splits: "Window layouts Tessera remembers for your apps."
        case .displays: "Rows, columns, spacing and last-window layouts."
        case .ring: "How you open the Ring and pick layouts."
        case .overlay: "Window appearance, Ring styling and theme colours."
        case .motion: "Animations, confirmations, tips and spoken feedback."
        case .about: ""
        }
    }
}

/// Sidebar groups, ordered by task. About sits in the sidebar brand footer rather than repeating as a row.
enum SettingsGroup: CaseIterable {
    case app, controls, windows, look, system

    var title: String? {
        switch self {
        case .app: nil
        case .controls: "Controls"
        case .windows: "Windows"
        case .look: "Presentation"
        case .system: "System"
        }
    }

    var panes: [SettingsPane] {
        switch self {
        case .app: [.general]
        case .controls: [.ring, .shortcuts, .cycles]
        case .windows: [.displays, .splits, .excludedApps]
        case .look: [.overlay, .preview, .motion]
        case .system: [.updates, .automation]
        }
    }
}
