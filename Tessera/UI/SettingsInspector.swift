import SwiftUI
import TesseraCore

/// A read-only example alongside the form, also hosted by the compact preview drawer.
struct SettingsInspector: View {
    enum Context { case docked, drawer }
    let model: SettingsModel
    let navigation: SettingsNavigation
    let context: Context
    let displays: [DisplayContext]
    var playbackEnabled = true
    let showDemo: () -> Void

    private var entry: SettingsEntry? { navigation.inspectedEntry }
    private var pane: SettingsPane { navigation.pane }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if context == .docked {
                HStack {
                    Label("Live Preview", systemImage: "sidebar.right")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 4)
                    demoButton
                }
                Divider()
            }
            switch pane {
            case .motion:
                if let anchor = entry?.anchor, SettingsPane.feedbackAnchors.contains(anchor) {
                    if let entry {
                        Text(entry.title)
                            .font(.system(.title3, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                    }
                    SettingsFeedbackEffect(settings: model.settings, anchor: anchor, playbackEnabled: playbackEnabled)
                } else {
                    MotionDemo(settings: model.settings, entry: entry, direction: navigation.ringIndex,
                               compact: context == .drawer, playbackEnabled: playbackEnabled,
                               replay: navigation.motionPreviewRequests)
                }
            case .ring, .overlay, .preview:
                VisualSettingsPreview(settings: model.settings, pane: pane, entry: entry,
                                      direction: navigation.ringIndex, compact: context == .drawer)
            default:
                Text(topicTitle)
                    .font(.system(.title3, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 40, alignment: .topLeading)
                    .accessibilityAddTraits(.isHeader)
                SettingsEffectView(model: model, pane: pane, entry: entry, displays: displays, playbackEnabled: playbackEnabled)
            }
            if context == .drawer { demoButton }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(context == .docked ? 16 : 10)
        .accessibilityElement(children: .contain)
    }

    private var topicTitle: String {
        let display = displays.first { $0.id.storageKey == navigation.displayKey } ?? displays.first
        if pane == .displays && entry?.anchor == "Columns" && display?.range.isPortrait == true { return "Rows" }
        if let entry { return entry.title }
        switch pane {
        case .displays: return "Display layout"
        case .cycles: return "Cycle steps"
        case .splits: return "Window layout"
        default: return pane.title
        }
    }

    @ViewBuilder private var demoButton: some View {
        if pane.hasLivePreview {
            Button(action: showDemo) { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .buttonStyle(.borderless)
                .help("Expand preview")
                .accessibilityLabel("Expand preview")
        }
    }
}

struct VisualSettingsPreview: View {
    let settings: TesseraSettings
    let pane: SettingsPane
    let entry: SettingsEntry?
    let direction: Int
    let compact: Bool
    var expanded = false

    private var anchor: String { entry?.anchor ?? "" }
    private var ring: RingSettings { settings.ring }
    private var index: Int { ring.wedges.indices.contains(direction) ? direction : 2 }
    private var action: WindowAction { ring.wedges.indices.contains(index) ? ring.wedges[index] : .rightHalf }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(entry?.title ?? defaultTitle)
                .font(.system(.title3, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            artwork
            Text(VisualSettingEffect.description(for: entry, pane: pane, settings: settings, direction: index))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var artwork: some View {
        if pane == .overlay && anchor == "Appearance" {
            WindowAppearanceSample(appearance: settings.appearance)
                .scaleEffect(expanded ? 1.3 : 1)
                .frame(height: expanded ? 122 : nil)
        } else if pane == .ring && anchor == "Press and release without moving to tile all windows" {
            RingTapSample(tilesOnRelease: ring.tapTilesWindows, artworkHeight: expanded ? 120 : 61)
        } else if entry?.section == "Drag to snap" {
            DragSnapSample(settings: settings, anchor: anchor)
                .frame(maxHeight: compact ? 96 : expanded ? 248 : nil)
        } else if pane == .preview || ["Snap preview", "Label", "Label text", "Outline of the current frame", "Dimming"].contains(anchor) {
            let sample = VisualSettingExamples.window(for: entry, pane: pane, settings: settings)
            if compact, let note = sample.note { sampleNote(note) }
            OverlaySample(theme: sample.theme, action: .rightHalf)
                .frame(maxHeight: compact ? 96 : expanded ? 248 : nil)
            if pane == .preview && ["Corner radius", "Match the window's corner radius", "Border width"].contains(anchor) {
                cornerDetail(theme: sample.theme)
            }
            if !compact, let note = sample.note { sampleNote(note) }
        } else {
            let sample = VisualSettingExamples.ring(for: entry, pane: pane, settings: settings)
            let showsTheme = pane == .overlay && (entry == nil || anchor == "Theme")
            if compact, let note = sample.notes.first { sampleNote(note) }
            if pane == .overlay && !sample.ring.showRing && (showsTheme || anchor == "Show the ring") {
                Label("Ring hidden", systemImage: "eye.slash").foregroundStyle(.secondary)
            } else {
                SettingsRingPreview(ring: sample.ring, theme: sample.theme, actionIndex: index, showsMotionDemo: pane != .overlay,
                                    initialSpan: sample.span, activationBand: sample.activationBand, keyboardSelection: sample.keyboard,
                                    keyboardNavigation: settings.ringKeyNavigation)
                    .frame(height: expanded ? 252 : compact ? 112 : showsTheme ? 158 : 195)
            }
            if showsTheme {
                OverlaySample(theme: sample.theme, action: .rightHalf)
                    .frame(maxHeight: compact ? 96 : expanded ? 248 : nil)
            } else if pane == .ring && entry?.section == "Size and gesture zones" && sample.activationBand == nil {
                GestureRangeSample(ring: sample.ring, anchor: anchor)
            }
            let details = compact ? sample.notes.dropFirst() : sample.notes[...]
            if !details.isEmpty { sampleNote(details.joined(separator: " ")) }
        }
    }

    private func cornerDetail(theme: Theme) -> some View {
        let preview = theme.preview
        let colour = Color(hex: theme.previewHex)
        let shape = RoundedRectangle(cornerRadius: preview.useWindowCornerRadius ? 10 : preview.cornerRadius)
        return HStack(spacing: 9) {
            shape.fill(colour.opacity(preview.opacity))
                .overlay { shape.strokeBorder(colour, lineWidth: preview.borderWidth) }
                .frame(width: 92, height: 72)
                .frame(width: 58, height: 40, alignment: .topLeading)
                .clipped()
            Text("Corner at actual size").font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func sampleNote(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var defaultTitle: String {
        switch pane {
        case .overlay: settings.themeName
        case .preview: settings.preview.style.displayName
        default: action.displayName
        }
    }
}
