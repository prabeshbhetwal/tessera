import AppKit
import SwiftUI
import TesseraCore

extension SettingsView {
    /// Snapshots and previews with a fixed list of displays.
    init(model: SettingsModel, navigation: SettingsNavigation, displays: [DisplayContext]) {
        self.init(model: model, navigation: navigation, displayModel: SettingsDisplays(displays))
    }

    /// Pane titles are fixed, so each sidebar text size is measured once.
    @MainActor private static var fittedWidths: [CGFloat: CGFloat] = [:]

    /// Fits the longest name at the user's system sidebar text size, including icons and row insets.
    @MainActor static func fittedSidebarWidth(_ rowSize: SidebarRowSize) -> CGFloat {
        let size: CGFloat = switch rowSize { case .small: 11; case .large: 15; default: 13 }
        if let cached = fittedWidths[size] { return cached }
        let font = NSFont.systemFont(ofSize: size, weight: .semibold)
        let longest = SettingsGroup.allCases.flatMap(\.panes).map { ($0.title as NSString).size(withAttributes: [.font: font]).width }
        let width = ceil(longest.max() ?? 0) + 60
        fittedWidths[size] = width
        return width
    }
}
