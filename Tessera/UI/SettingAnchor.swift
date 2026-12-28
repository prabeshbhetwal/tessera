import SwiftUI
import TesseraCore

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
    /// The last request, once the row's own controls have had their chance to take the keyboard.
    @State private var standIn: Int?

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
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                standIn = focusRequest
            }
            .background {
                if let standIn {
                    FocusStandIn(label: SettingsCatalog.entries.first { $0.id == id }?.title ?? anchor).id(standIn)
                }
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

/// Takes the keyboard for a revealed row whose controls can't: macOS gives switches and buttons the keyboard only while
/// Keyboard navigation is on. It draws nothing, never takes the keyboard from anything else, and Tab carries on from it.
private struct FocusStandIn: NSViewRepresentable {
    let label: String

    func makeNSView(context: Context) -> RowView { RowView(label: label) }
    func updateNSView(_ view: RowView, context: Context) {}

    final class RowView: NSView {
        private let label: String
        private var taking = false
        private var hasKeyboard: Bool { window?.firstResponder === self }

        init(label: String) {
            self.label = label
            super.init(frame: .zero)
            focusRingType = .none
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("Not loaded from a nib") }

        override var acceptsFirstResponder: Bool { taking || hasKeyboard }
        override var canBecomeKeyView: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Later, so focus never moves in the middle of a SwiftUI update.
            Task { [weak self] in self?.takeKeyboard() }
        }

        private func takeKeyboard() {
            guard let window, window.firstResponder === window else { return }
            taking = true
            window.makeFirstResponder(self)
            taking = false
        }

        override func isAccessibilityElement() -> Bool { hasKeyboard }
        override func accessibilityRole() -> NSAccessibility.Role? { .group }
        override func accessibilityLabel() -> String? { label }
    }
}
