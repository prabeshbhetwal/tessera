import SwiftUI

extension EnvironmentValues {
    /// Key of the pane being shown (`SettingsPane` case name), so anchors build the same ids as the catalog.
    @Entry var settingsPaneKey = ""
    /// Id of the row a search result just revealed; that row draws a highlight until it is cleared.
    @Entry var settingsHighlight: String?
    @Entry var settingsInspector: SettingsNavigation?
    /// Told when a slider drag starts and ends, so a drag is saved once, at its final value.
    @Entry var settingsAdjusting: SettingsModel?
}

extension View {
    /// Tags a settings row so a search result can scroll to it and highlight it. `anchor` must match the
    /// entry's anchor in `SettingsCatalog` (a core test checks every catalog anchor is tagged here).
    /// A nil anchor leaves the view as it is.
    @ViewBuilder func settingAnchor(_ anchor: String?) -> some View {
        if let anchor { modifier(SettingAnchor(anchor: anchor)) } else { self }
    }
}

private struct SettingAnchor: ViewModifier {
    let anchor: String
    @Environment(\.settingsPaneKey) private var pane
    @Environment(\.settingsHighlight) private var highlight
    @Environment(\.settingsInspector) private var inspector
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var keyboardFocus: Bool
    @AccessibilityFocusState private var voiceOverFocus: Bool

    func body(content: Content) -> some View {
        let id = "\(pane)/\(anchor)"
        let lit = highlight == id
        // Read only by the lit row, so another reveal never redraws the rest.
        let focusRequest = lit ? inspector?.focusRequest : nil
        let inspected = inspector?.inspectedEntry?.id == id
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Group {
            if let inspector, inspector.pane.key == pane, inspector.pane.previews(anchor) {
                content
                    .onHover { over in if over { inspector.inspect(anchor, in: pane) } }
                    .simultaneousGesture(TapGesture().onEnded { inspector.inspect(anchor, in: pane) })
                    .accessibilityAction(named: Text("Show in live preview")) { inspector.inspect(anchor, in: pane) }
            } else {
                content
            }
        }
            .id(id)
            .focused($keyboardFocus)
            .accessibilityFocused($voiceOverFocus)
            .task(id: focusRequest) {
                guard focusRequest != nil else { return }
                // The pane lays out and scrolls to the row first (`SettingsView.scrollToHighlight`).
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                keyboardFocus = true
                voiceOverFocus = true
            }
            .background {
                shape.fill(Color.accentColor.opacity(lit ? 0.14 : inspected ? 0.06 : 0))
                    .overlay(shape.strokeBorder(Color.accentColor.opacity(lit ? 0.85 : 0), lineWidth: 2))
                    .overlay(alignment: .leading) {
                        if inspected && !lit {
                            Capsule().fill(.tint).frame(width: 2).padding(.vertical, 5)
                        }
                    }
                    .padding(.horizontal, lit ? 0 : -2)
                    .padding(.vertical, lit ? 0 : -2)
                    .allowsHitTesting(false)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: lit)
    }
}
