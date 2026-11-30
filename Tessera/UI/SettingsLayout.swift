import SwiftUI

/// Keeps the preview docked until it can no longer fit beside the shortest useful form.
@MainActor
struct SettingsLayout {
    static let maxSidebarWidth: CGFloat = 280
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

    init(size: CGSize, fittedSidebar: CGFloat, prefersCompact: Bool, rememberedSidebar: CGFloat, hasLivePreview: Bool) {
        self.size = size
        inset = size.width < 600 ? 8 : 14
        gap = size.width < 600 ? 8 : 12
        let docked = hasLivePreview && size.width >= 730
        showsPreviewDrawer = hasLivePreview && !docked
        previewWidth = docked ? min(310, max(228, size.width * 0.255)) : 0
        let available = size.width - inset * 2 - gap * (docked ? 2 : 1) - previewWidth
        let sidebarCap = min(Self.maxSidebarWidth, available - 325)
        forcesCompactSidebar = size.width < 600 || showsPreviewDrawer || sidebarCap < fittedSidebar
        let preferred = rememberedSidebar > 0 ? rememberedSidebar : fittedSidebar + 12
        sidebarWidth = forcesCompactSidebar || prefersCompact ? SettingsRail.width : min(max(preferred, fittedSidebar), sidebarCap)
        paneWidth = max(1, available - sidebarWidth)
    }
}
