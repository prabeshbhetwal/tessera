import SwiftUI
import TesseraCore

@MainActor
enum VisualSettingEffect {
    static func description(for entry: SettingsEntry?, pane: SettingsPane, settings s: TesseraSettings,
                            direction: Int, reduceMotion: Bool) -> String {
        let anchor = entry?.anchor ?? ""
        let r = s.ring
        let p = s.preview
        let theme = s.activeTheme
        let name = r.wedges.indices.contains(direction) ? r.wedges[direction].displayName : "Right half"
        if anchor == "Restore Defaults" {
            switch pane {
            case .ring: return "Restores the trigger chord, eight directions, gestures and keyboard navigation. Your Ring styling and motion preferences are kept."
            case .preview: return "Restores the window fill, border, labels and surrounding-window settings. Your theme colours and motion preferences are kept."
            case .overlay: return "Returns the window appearance, Ring styling and colour palette to their defaults. Your saved themes and Window Preview settings are kept."
            default: return "Restores Ring animation, snap speed and the selected theme’s preview transition settings."
            }
        }
        switch pane {
        case .ring:
            switch anchor {
            case "Chord": return "Hold \(ModifierKey.describe(s.trigger.keyCodes)) to open the Ring. Release the chord to apply the selected layout."
            case "Directions: flick towards a layout": return r.directions ? "A short movement towards an icon selects its layout." : "Selecting a layout by flicking is off."
            case "Pointing: a longer move picks a column of the grid": return r.pointing ? "Move beyond the direction area to select a column or portrait row." : "Moving beyond the Ring keeps the gesture out of grid selection."
            case "Click while pointing to span several columns": return r.clickToSpan && r.pointing ? "Click while pointing to start a span, then move across the columns to include." : "Click-to-span is inactive. It needs Pointing and the span option enabled."
            case "Scroll while holding to change the column count": return r.scrollChangesColumns ? "Scrolling while the chord is held changes how many slots fit across the display." : "Scrolling while holding the chord leaves the slot count unchanged."
            case "Press and release without moving to tile all windows": return r.tapTilesWindows ? "Pressing and releasing the chord in place tiles eligible windows on the display." : "Releasing the chord in the middle cancels the gesture."
            case "Radius": return "The layout icons sit \(points(r.radius)) from the centre. Letting go within \(points(r.cancelRadius)) cancels."
            case "Thickness": return "The direction band is \(points(r.thickness)) wide. Its inner edge sets a cancellation radius of \(points(r.cancelRadius))."
            case "Point threshold": return "At \(points(r.flickDistance)) from the centre a flick becomes a grid selection when both gestures are enabled."
            case "Top band": return "Pointing in the top \(percent(r.topBand)) of a landscape display selects the top half of a column."
            case "Bottom band": return "Pointing in the bottom \(percent(r.bottomBand)) of a landscape display selects the bottom half of a column."
            case "Navigate the open ring with the keyboard": return s.ringKeyNavigation ? "With the Ring open, use the arrow keys to choose slots and Return to apply." : "The open Ring ignores navigation keys."
            default: return "\(RingPane.directions[direction]) is assigned to \(name). Changing its layout updates that direction in the Ring."
            }
        case .preview:
            switch anchor {
            case "Fill the preview with", "":
                switch p.style {
                case .tint: return "A tinted frame shows where the window will land."
                case .snapshot: return "The example uses a sample window. A real window snapshot requires Screen Recording permission. Until granted, Tessera shows the tinted frame."
                case .appIcon: return "The moving app’s icon appears inside the destination frame."
                }
            case "Fill opacity": return "The destination fill is \(percent(p.opacity)) opaque. The outline and label are drawn separately."
            case "Border width": return p.borderWidth == 0 ? "The destination frame has no border." : "The destination frame has a \(points(p.borderWidth)) border."
            case "Corner radius", "Match the window's corner radius": return p.useWindowCornerRadius ? "The preview follows the standard window corner radius." : "The preview uses a corner radius of \(points(p.cornerRadius))."
            case "Show a label on the preview", "Size in points", "Slot name", "Position":
                let parts = [p.labelShowsSize ? "size in points" : nil, p.labelShowsSlot ? "layout name" : nil].compactMap { $0 }
                guard p.showLabel && !parts.isEmpty else { return "The destination label is hidden. Enable the label and at least one of its two parts to show it." }
                return "The label shows the \(parts.joined(separator: " and ")) at the \(p.labelPosition == .bottom ? "bottom" : "centre") of the destination."
            case "Dim the windows the preview covers", "Dim strength": return p.showNeighbours ? "A window covered by the destination dims by \(percent(p.dimStrength))." : "Covered windows retain their usual brightness."
            default: return p.showCurrentOutline ? "A dashed outline marks the window’s starting frame while the filled rectangle marks its destination." : "Only the destination is outlined. The moving window’s starting frame has no dashed outline."
            }
        case .motion:
            if reduceMotion { return "macOS Reduce Motion is on. This example changes immediately. Your selected timing applies when Reduce Motion is off." }
            switch anchor {
            case "Speed", "Duration": return s.snapSeconds == 0 ? "Snapped windows move to their new frames instantly." : "A snapped window takes \(seconds(s.snapSeconds)) to reach its new frame."
            case "Animate the preview between selections", "Spring response":
                return p.morph && p.springResponse > 0 ? "The destination moves between layouts with a \(seconds(p.springResponse)) spring response. Try the transition to see it." : "The destination changes immediately when you choose another layout."
            default: return r.selectionMotionEnabled ? "The marker travels to the selected layout. Nearby icons lift briefly as it passes." : "The selection marker switches directly to the new layout."
            }
        default:
            switch anchor {
            case "Appearance": return "Settings and setup use \(s.appearance.displayName). The overlay uses the colours in \(theme.name)."
            case "Show the ring": return r.showRing ? "The Ring is visible while the trigger is held." : "The Ring is hidden. Its directional gestures remain available."
            case "Action name and input hints": return r.showActionLabels ? "The selected layout appears in the Ring caption with its input hint." : "The Ring shows the selected icon with its caption hidden."
            case "Layout icons": return r.iconStyle == .layouts ? "Each icon shows the portion of the screen its layout occupies." : "Each direction is drawn as an arrow."
            case "Dashed circle where pointing begins": return r.showBoundary && r.directions && r.pointing && r.showRing ? "The dashed circle marks where the pointer enters grid selection." : "The pointing threshold is unmarked. The circle needs the visible Ring and both gesture modes."
            case "Frosted background": return r.frosted ? "A frosted backdrop separates the layout glyphs from the desktop." : "Layout glyphs appear directly over the desktop."
            case "Grid lines while picking a column": return r.showGrid ? "Grid guides show the available slots when picking a column." : "Grid guides are hidden when picking a column."
            case "Number the grid's columns": return r.showGrid && r.showColumnNumbers ? "Each grid slot shows its number while selecting a column." : "The grid’s slot numbers are hidden."
            case "Pointing hint", "Show the hint again":
                return r.pointing && r.clickToSpan && r.pointingHintDue ? "The next qualifying pointing session shows the hint for extending a span." : "The pointing hint is currently inactive. It appears during the first qualifying click-to-span sessions."
            case "Ring": return "Ring surfaces use \(theme.ring.fillHex)."
            case "Ring tint": return "Ring surfaces use the theme tint at \(percent(theme.ring.opacity)) strength."
            case "Lines and icons": return "Unselected layout strokes use \(theme.ring.strokeHex)."
            case "Selected layout": return "The selected layout and its orbit marker use \(theme.accentHex)."
            case "Grid": return "Grid lines use \(theme.ring.gridHex) while grid guides are enabled."
            case "Snap preview": return "The destination fill and border use \(theme.previewHex)."
            case "Label": return "The preview label’s background uses \(theme.labelHex) when labels are enabled."
            case "Label text": return "The preview label’s lettering uses \(theme.labelTextHex)."
            case "Outline of the current frame": return "The starting frame uses \(theme.outlineHex) when its outline is enabled in Window Preview."
            case "Dimming": return "Covered windows use \(theme.dimHex) at the strength set in Window Preview."
            case "Save theme": return "Save stores the current colours and preview styling together under the name you enter."
            case "Show on Screen": return "Show on Screen displays the configured overlay on your desktop for three seconds."
            default: return "\(theme.name) supplies the Ring and window-preview colours. Selecting another theme also loads its preview styling."
            }
        }
    }

    private static func points(_ value: Double) -> String { "\(value.formatted(.number.precision(.fractionLength(0...1)))) pt" }
    private static func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0))) }
    private static func seconds(_ value: Double) -> String { "\(value.formatted(.number.precision(.fractionLength(0...2)))) s" }
}
