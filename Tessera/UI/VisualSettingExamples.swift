import SwiftUI
import TesseraCore

/// Small demonstrations use a copy of the appearance settings. An example can turn on a
/// prerequisite while leaving the stored option and the setting being inspected intact.
@MainActor
enum VisualSettingExamples {
    struct RingExample {
        var ring: RingSettings
        var theme: Theme
        var span: ColumnSpan? = nil
        var activationBand: Band? = nil
        var keyboard = false
        var notes: [String] = []

        mutating func enablePointing() {
            guard !ring.pointing else { return }
            ring.pointing = true
            notes.append("Example with Pointing on.")
        }

        mutating func enableGrid() {
            guard !ring.showGrid else { return }
            ring.showGrid = true
            notes.append("Example with grid lines on.")
        }

        mutating func revealRing() {
            guard !ring.showRing else { return }
            ring.showRing = true
            notes.append("Example with the Ring shown.")
        }

        mutating func enableDirections() {
            guard !ring.directions else { return }
            ring.directions = true
            notes.append("Example with Directions on.")
        }
    }

    struct WindowExample {
        var theme: Theme
        var note: String?
    }

    static func ring(for entry: SettingsEntry?, pane: SettingsPane, settings: TesseraSettings) -> RingExample {
        var sample = RingExample(ring: settings.ring, theme: settings.activeTheme)
        if pane == .motion {
            sample.revealRing()
            sample.enableDirections()
            return sample
        }
        let anchor = entry?.anchor ?? ""
        let single = ColumnSpan(columns: 1...1, band: .full)
        switch anchor {
        case "Pointing: a longer move picks a column of the grid":
            if sample.ring.pointing { sample.span = single }
        case "Click while pointing to span several columns":
            sample.enablePointing()
            sample.span = sample.ring.clickToSpan ? ColumnSpan(columns: 1...2, band: .full) : single
        case "Top band", "Bottom band":
            sample.enablePointing()
            let isTop = anchor == "Top band"
            let fraction = isTop ? sample.ring.topBand : sample.ring.bottomBand
            sample.activationBand = isTop ? .top : .bottom
            sample.span = ColumnSpan(columns: 1...1, band: fraction > 0 ? (isTop ? .top : .bottom) : .full)
        case "Navigate the open ring with the keyboard":
            if settings.ringKeyNavigation {
                sample.span = single
                sample.keyboard = true
            }
        case "Grid lines while picking a column", "Number the grid's columns", "Grid":
            if !sample.ring.pointing && !settings.ringKeyNavigation { sample.enablePointing() }
            if anchor != "Grid lines while picking a column" { sample.enableGrid() }
            sample.span = single
            sample.keyboard = !sample.ring.pointing
        case "Pointing hint":
            sample.enablePointing()
            sample.span = single
            if !sample.ring.clickToSpan || !sample.theme.preview.showLabel ||
                (!sample.theme.preview.labelShowsSize && !sample.theme.preview.labelShowsSlot) {
                sample.ring.clickToSpan = true
                sample.theme.preview.showLabel = true
                sample.theme.preview.labelShowsSlot = true
                sample.notes.append("Example with click-to-span and its preview label enabled.")
            }
            if sample.ring.showPointingHint && !sample.ring.pointingHintDue {
                sample.ring.pointingHintsSeen = 0
                sample.notes.append("This example shows the hint from an early session. You have already seen it.")
            }
        case "Dashed circle where pointing begins":
            sample.revealRing()
            sample.enablePointing()
            sample.enableDirections()
        case "Action name and input hints", "Layout icons", "Frosted background",
            "Ring", "Ring tint", "Lines and icons", "Selected layout", "Radius", "Thickness":
            sample.revealRing()
            sample.enableDirections()
            if ["Ring", "Ring tint"].contains(anchor), sample.ring.iconStyle == .arrows {
                sample.ring.iconStyle = .layouts
                sample.notes.append("Example with layout pictures, which use the ring tint behind their glyphs.")
            }
            if anchor == "Ring", sample.theme.ring.opacity == 0 {
                sample.theme.ring.opacity = 0.35
                sample.notes.append("Colour example with visible Ring tint.")
            }
        default:
            break
        }
        if pane == .overlay, entry?.section == "Grid and hints", sample.span == nil {
            if !sample.ring.pointing && !settings.ringKeyNavigation { sample.enablePointing() }
            sample.span = single
        }
        return sample
    }

    static func window(for entry: SettingsEntry?, pane: SettingsPane, settings: TesseraSettings) -> WindowExample {
        var theme = settings.activeTheme
        var preview = theme.preview
        var note: String?
        let anchor = entry?.anchor ?? ""
        let isColour = pane == .overlay
        switch anchor {
        case "Snap preview":
            if preview.style != .tint || (preview.opacity == 0 && preview.borderWidth == 0) {
                preview.style = .tint
                if preview.opacity == 0 && preview.borderWidth == 0 { preview.opacity = 0.35 }
                note = "Colour example with a visible tinted destination."
            }
        case "Label", "Label text", "Position":
            if !preview.showLabel || (!preview.labelShowsSize && !preview.labelShowsSlot) {
                preview.showLabel = true
                if !preview.labelShowsSize && !preview.labelShowsSlot { preview.labelShowsSlot = true }
                note = "Example with the preview label shown."
            }
        case "Size in points", "Slot name":
            if !preview.showLabel {
                preview.showLabel = true
                note = "Example with preview labels enabled."
            }
        case "Outline of the current frame":
            if !preview.showCurrentOutline {
                preview.showCurrentOutline = true
                note = "Colour example with the current-frame outline on."
            }
        case "Dim strength", "Dimming":
            if !preview.showNeighbours || (isColour && preview.dimStrength == 0) {
                preview.showNeighbours = true
                if isColour && preview.dimStrength == 0 { preview.dimStrength = 0.35 }
                note = "Example with covered-window dimming on."
            }
        case "Corner radius":
            if preview.useWindowCornerRadius {
                preview.useWindowCornerRadius = false
                note = "Example with window corner matching off."
            }
        default:
            break
        }
        theme.preview = preview
        return WindowExample(theme: theme, note: note)
    }
}
