import SwiftUI

/// Keeps the preview docked until it can no longer fit beside the shortest useful form.
@MainActor
struct SettingsLayout {
    static let maxSidebarWidth: CGFloat = 280
    // Leave room for ordinary cycle steps. Longer spans wrap their controls.
    static let minimumEditorWidth: CGFloat = 412
    let size: CGSize
    let inset: CGFloat
    let gap: CGFloat
    let previewWidth: CGFloat
    let sidebarWidth: CGFloat
    let paneWidth: CGFloat
    let forcesCompactSidebar: Bool
    let showsPreviewDrawer: Bool

    var previewDocked: Bool { previewWidth > 0 }
    var compactSidebar: Bool { sidebarWidth == SettingsRail.width }
    var drawerHeight: CGFloat { min(210, max(84, size.height * 0.33)) }

    init(size: CGSize, fittedSidebar: CGFloat, prefersCompact: Bool, rememberedSidebar: CGFloat, hasLivePreview: Bool, previewVisible: Bool = true) {
        self.size = size
        inset = size.width < 600 ? 8 : 14
        gap = size.width < 600 ? 8 : 12
        // Use the same sidebar budget on every pane so switching tabs never moves the form.
        let canDock = size.width >= 760
        let docked = hasLivePreview && canDock && previewVisible
        showsPreviewDrawer = hasLivePreview && !canDock
        let column = min(310, max(228, size.width * 0.255))
        previewWidth = docked ? column : 0
        let available = size.width - inset * 2 - gap - (docked ? gap + column : 0)
        let sidebarCap = min(Self.maxSidebarWidth, size.width - inset * 2 - gap * 2 - column - Self.minimumEditorWidth)
        forcesCompactSidebar = !canDock || sidebarCap < fittedSidebar
        let preferred = rememberedSidebar > 0 ? rememberedSidebar : fittedSidebar + 12
        sidebarWidth = forcesCompactSidebar || prefersCompact ? SettingsRail.width : min(max(preferred, fittedSidebar), sidebarCap)
        paneWidth = max(1, available - sidebarWidth)
    }
}
