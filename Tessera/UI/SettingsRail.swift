import SwiftUI

/// The compact rail shares its scroll and keyboard navigation with the titled sidebar.
struct SettingsRail: View {
    @Bindable var navigation: SettingsNavigation
    @FocusState private var focused: Bool

    static let width: CGFloat = 56

    var body: some View {
        SettingsSidebar(navigation: navigation, compact: true, focused: $focused)
    }
}
