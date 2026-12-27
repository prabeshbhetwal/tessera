import SwiftUI
import TesseraCore

/// The title bar's search field. Its own view, so only it re-renders as the query is typed.
struct SettingsSearchField: View {
    @Bindable var navigation: SettingsNavigation
    let width: CGFloat

    /// The search field's text. Typing opens the results under the field; clearing it closes them.
    private var query: Binding<String> {
        Binding(get: { navigation.query }, set: { text in
            navigation.query = text
            // Observation reports even a same-value write, so only a flip may re-render the window.
            if navigation.resultsOpen != navigation.isSearching { navigation.resultsOpen = navigation.isSearching }
        })
    }

    var body: some View {
        SearchField(text: query, focusRequests: navigation.searchFocusRequests,
                    onKey: navigation.pressSearchKey, onFocus: navigation.reopenResults,
                    onDismiss: { if navigation.resultsOpen { navigation.resultsOpen = false } })
            .frame(width: width)
            .overlay(alignment: .trailing) {
                if navigation.query.isEmpty, width >= 160 {
                    MiniKeycap("⌘F")
                        .padding(.trailing, 7)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// Points Live Preview at whatever setting just changed. Only this empty view observes the whole settings
/// value, so a slider drag doesn't re-render the Settings window around it.
struct SettingsChangeInspector: View {
    let model: SettingsModel
    let navigation: SettingsNavigation

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: model.settings) { old, new in navigation.inspectChange(from: old, to: new) }
    }
}
