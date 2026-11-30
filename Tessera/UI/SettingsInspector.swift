import SwiftUI
import TesseraCore

/// A read-only example alongside the form, also hosted by the compact preview drawer.
struct SettingsInspector: View {
    enum Context { case docked, drawer }
    let model: SettingsModel
    let navigation: SettingsNavigation
    let context: Context
    let displays: [DisplayContext]
    let showDemo: () -> Void

    private var entry: SettingsEntry? { navigation.inspectedEntry }
    private var pane: SettingsPane { entry.flatMap { SettingsPane(key: $0.pane) } ?? navigation.pane }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if context == .docked {
                HStack {
                    Label("Live preview", systemImage: "sidebar.right")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 4)
                    demoButton
                }
                Divider()
            }
            switch pane {
            case .ring, .overlay, .preview, .motion:
                VisualSettingsPreview(settings: model.settings, pane: pane, entry: entry,
                                      direction: navigation.ringIndex, compact: context == .drawer)
            default:
                if let entry {
                    Text(entry.title)
                        .font(.system(.title3, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
                SettingsEffectView(model: model, pane: pane, entry: entry, displays: displays)
            }
            if context == .drawer { demoButton }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(context == .docked ? 16 : 10)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var demoButton: some View {
        if SettingsDemo.exists(for: pane) {
            Button(action: showDemo) { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .buttonStyle(.borderless)
                .help("Open expanded layout demo")
                .accessibilityLabel("Open expanded layout demo")
        }
    }
}

private struct VisualSettingsPreview: View {
    let settings: TesseraSettings
    let pane: SettingsPane
    let entry: SettingsEntry?
    let direction: Int
    let compact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var alternate = false

    private var anchor: String { entry?.anchor ?? "" }
    private var ring: RingSettings { settings.ring }
    private var index: Int { ring.wedges.indices.contains(direction) ? direction : 2 }
    private var action: WindowAction { ring.wedges.indices.contains(index) ? ring.wedges[index] : .rightHalf }
    private var alternateAction: WindowAction { action == .leftHalf ? .rightHalf : .leftHalf }

    private var ringExample: Bool {
        switch pane {
        case .ring: true
        case .motion: entry == nil || anchor == "Animate Ring selection"
        case .overlay: entry?.section != "Preview and label colours"
        default: false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(entry?.title ?? defaultTitle)
                .font(.system(.title3, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if compact { explanation }
            if ringExample {
                SettingsRingPreview(ring: ring, theme: settings.activeTheme, actionIndex: index, showsMotionDemo: pane != .overlay,
                                    previewGrid: entry?.section == "Grid and hints" || entry?.section == "Ring keyboard" || anchor == "Grid",
                                    keyboardNavigation: settings.ringKeyNavigation)
                    .frame(height: compact ? 125 : 195)
                if pane == .ring && entry?.section == "Size and zones" {
                    GestureRangeSample(ring: ring, anchor: anchor)
                }
            } else {
                OverlaySample(theme: settings.activeTheme, action: alternate && pane == .motion ? alternateAction : action)
                if pane == .preview && ["Corner radius", "Match the window's corner radius", "Border width"].contains(anchor) {
                    cornerDetail
                }
                if pane == .motion {
                    Button {
                        withAnimation(exampleAnimation) { alternate.toggle() }
                    } label: { Label("Try transition", systemImage: "play.fill") }
                    .controlSize(.small)
                    .onChange(of: settings.snapSeconds) { _, _ in withAnimation(exampleAnimation) { alternate.toggle() } }
                    .onChange(of: settings.preview.springResponse) { _, _ in withAnimation(exampleAnimation) { alternate.toggle() } }
                    .onChange(of: settings.preview.morph) { _, _ in withAnimation(exampleAnimation) { alternate.toggle() } }
                }
            }
            if !compact { explanation }
        }
    }

    private var cornerDetail: some View {
        let p = settings.preview
        let colour = Color(hex: settings.activeTheme.previewHex)
        let shape = RoundedRectangle(cornerRadius: p.useWindowCornerRadius ? 10 : p.cornerRadius)
        return HStack(spacing: 9) {
            shape.fill(colour.opacity(p.opacity))
                .overlay { shape.strokeBorder(colour, lineWidth: p.borderWidth) }
                .frame(width: 92, height: 72)
                .frame(width: 58, height: 40, alignment: .topLeading)
                .clipped()
            Text("Corner at actual size").font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var explanation: some View {
        Text(VisualSettingEffect.description(for: entry, pane: pane, settings: settings, direction: index, reduceMotion: reduceMotion))
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var defaultTitle: String {
        switch pane {
        case .overlay: settings.themeName
        case .preview: settings.preview.style.displayName
        case .motion: "Ring selection"
        default: action.displayName
        }
    }

    private var exampleAnimation: Animation? {
        guard !reduceMotion else { return nil }
        if entry?.section == "Preview morph" {
            guard settings.preview.morph && settings.preview.springResponse > 0 else { return nil }
            return .spring(response: settings.preview.springResponse, dampingFraction: 0.85)
        }
        return settings.snapSeconds > 0 ? .easeOut(duration: settings.snapSeconds) : nil
    }
}
