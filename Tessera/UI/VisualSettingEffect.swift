import SwiftUI
import TesseraCore

@MainActor
enum VisualSettingEffect {
    static func description(for entry: SettingsEntry?, pane: SettingsPane, settings s: TesseraSettings,
                            direction: Int) -> String {
        let anchor = entry?.anchor ?? ""
        let r = s.ring
        let p = s.preview
        let theme = s.activeTheme
        let name = r.wedges.indices.contains(direction) ? r.wedges[direction].displayName : "Right half"
        if anchor == "Restore Defaults" {
            switch pane {
            case .ring: return "Restores the trigger chord, eight directions, gestures, drag to snap and keyboard navigation. Your Ring styling and motion preferences are kept."
            case .preview: return "Restores the window fill, border, labels and surrounding-window settings. Your theme colours and motion preferences are kept."
            case .overlay: return "Returns the window appearance, Ring styling and colour palette to their defaults. Your saved themes and Window Preview settings are kept."
            default: return "Restores Ring animation, snap speed, preview transitions, messages, tips and spoken feedback. Your tip history is kept."
            }
        }
        if entry?.section == "Drag to snap" { return DragSnapSample.description(anchor, s.dragSnap, SystemTilingWatch.shared.value) }
        switch pane {
        case .ring:
            switch anchor {
            case "Chord": return "Hold \(ModifierKey.describe(s.trigger.keyCodes)) to open the Ring. Release the chord to apply the selected layout."
            case "Directions: flick towards a layout":
                if r.directions { return "A short movement towards an icon selects its layout." }
                return r.pointing ? "A move outside the centre goes straight to the grid." : "Enable a pointer gesture to choose a layout by moving."
            case "Pointing: slow down to pick a column":
                if r.pointing {
                    return r.directions
                        ? "Slow down or pause beyond the point threshold to pick a column or portrait row."
                        : "Move outside the centre to pick a column or portrait row."
                }
                return r.directions ? "A longer movement continues to select direction layouts." : "Enable a pointer gesture to choose a layout by moving."
            case "Click while pointing to span several columns":
                guard r.pointing else { return "Enable Pointing to use click-to-span." }
                return r.clickToSpan ? "Click an anchor column and move across the columns to include." : "Pointing selects one column at a time."
            case "Scroll while holding to change the column count": return r.scrollChangesColumns ? "Scrolling while the chord is held changes how many slots fit across the display." : "Scrolling while holding the chord leaves the slot count unchanged."
            case "Press and release without moving to tile all windows":
                return r.tapTilesWindows
                    ? "Press and release in place to tile eligible windows. The example uses equal shares for a group without a saved split."
                    : "The chord release cancels and the windows stay where they are."
            case "Radius": return "The layout icons sit \(points(r.radius)) from the centre. Letting go within \(points(r.cancelRadius)) cancels."
            case "Thickness": return "The direction band is \(points(r.thickness)) wide. Its inner edge sets a cancellation radius of \(points(r.cancelRadius))."
            case "Point threshold": return "When both gestures are enabled, slow down or pause at least \(points(r.flickDistance)) from the centre to pick a column or row."
            case "Top band": return r.topBand > 0 ? "Pointing in the top \(percent(r.topBand)) of a landscape display selects the top half of a column." : "The top zone is off. Pointing at the top selects the full column."
            case "Bottom band": return r.bottomBand > 0 ? "Pointing in the bottom \(percent(r.bottomBand)) of a landscape display selects the bottom half of a column." : "The bottom zone is off. Pointing at the bottom selects the full column."
            case "Navigate the open ring with the keyboard": return s.ringKeyNavigation ? "With the Ring open, use the arrow keys to choose slots and Return to apply." : "The open Ring ignores navigation keys."
            default:
                let facing = RingPane.directions.indices.contains(direction) ? RingPane.directions[direction] : "Right"
                return "\(facing) is assigned to \(name). Changing its layout updates that direction in the Ring."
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
            case "Corner radius":
                return p.useWindowCornerRadius ? "The saved \(points(p.cornerRadius)) radius applies when window corner matching is off."
                    : "The preview uses a corner radius of \(points(p.cornerRadius))."
            case "Match the window's corner radius":
                return p.useWindowCornerRadius ? "The preview uses a standard 10 pt window corner radius."
                    : "The preview uses a custom corner radius of \(points(p.cornerRadius))."
            case "Show a label on the preview", "Size in points", "Slot name", "Position":
                let parts = [p.labelShowsSize ? "size in points" : nil, p.labelShowsSlot ? "layout name" : nil].compactMap { $0 }
                guard p.showLabel && !parts.isEmpty else { return "Enable the destination label and at least one of its two parts to show it." }
                return "The label shows the \(parts.joined(separator: " and ")) at the \(p.labelPosition == .bottom ? "bottom" : "centre") of the destination."
            case "Dim strength": return "Covered windows and the background behind tips share this strength (\(percent(p.dimStrength))). You can turn each effect on separately."
            case "Dim the windows the preview covers":
                return p.showNeighbours ? "A window covered by the destination dims by \(percent(p.dimStrength))." : "Covered windows retain their usual brightness."
            case "Outline where neighbours will move": return p.showNeighbourGoals ? "A thin outline marks where a neighbour that makes room will end up. Nothing is drawn when Tessera can’t be sure." : "Neighbours that make room move without being outlined first."
            default: return p.showCurrentOutline ? "A dashed outline marks the window’s starting frame while the filled rectangle marks its destination." : "Only the destination is outlined. The moving window’s starting frame has no dashed outline."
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
            case "Ring": return "Sets the fill colour behind the Ring’s layout glyphs."
            case "Ring tint": return "Ring surfaces use the theme tint at \(percent(theme.ring.opacity)) strength."
            case "Lines and icons": return "Sets the stroke colour of unselected Ring icons and outlines."
            case "Selected layout": return "Sets the highlight colour for the active layout and its selection indicator."
            case "Grid": return "Sets the colour of grid lines while grid guides are enabled."
            case "Snap preview": return "Sets the fill and border colour of the destination frame."
            case "Label": return "Sets the preview label’s background colour when labels are enabled."
            case "Label text": return "Sets the lettering colour on the preview label."
            case "Outline of the current frame": return "Sets the dashed outline colour for the window’s starting frame when enabled in Window Preview."
            case "Dimming": return "Sets the shade colour over covered windows at the strength set in Window Preview."
            case "Save theme": return "Saves the current colours and preview styling together under a theme name."
            case "Show on Screen": return "Displays the configured Ring and preview on your desktop for three seconds."
            default: return "\(theme.name) supplies the Ring and window-preview colours. Selecting another theme also loads its preview styling."
            }
        }
    }

    private static func points(_ value: Double) -> String { "\(value.formatted(.number.precision(.fractionLength(0...1)))) pt" }
    private static func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0))) }
}
