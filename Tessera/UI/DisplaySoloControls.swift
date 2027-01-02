import SwiftUI
import TesseraCore

extension SoloMode {
    var title: String {
        switch self {
        case .fill: "Fill display"
        case .keep: "Keep size and position"
        case .third: "Centred third"
        case .half: "Centred half"
        case .twoThirds: "Centred two-thirds"
        case .custom: "Custom size and position"
        }
    }
}

struct DisplaySoloControls: View {
    @Bindable var model: SettingsModel
    let display: DisplayContext
    let tagged: Bool
    let inspect: (String) -> Void
    @Environment(\.settingsHighlight) private var highlight
    @State private var expanded = false

    private var layout: SoloLayout { model.settings.soloLayout(on: display) ?? SoloLayout() }
    private var effective: SoloLayout { model.settings.effectiveSoloLayout(on: display) }
    private var apps: [String] { Set(effective.apps.keys).union(effective.keepApps).sorted() }
    static let title = "When one window remains"
    static let learning = "Learn manual moves and resizes"
    static let opening = "Apply when opening alone"
    static let anchors = [title, learning, opening]

    private func update(_ anchor: String, _ change: (inout SoloLayout) -> Void) {
        var next = layout
        change(&next)
        model.settings.setSoloLayout(next, on: display)
        inspect(anchor)
    }

    private func toggle(_ field: WritableKeyPath<SoloLayout, Bool>, _ anchor: String) -> Binding<Bool> {
        Binding(get: { layout[keyPath: field] }, set: { value in update(anchor) { $0[keyPath: field] = value } })
    }

    var body: some View {
        let settings = model.settings
        Picker(Self.title, selection: Binding(get: { layout.mode }, set: { mode in
            update(Self.title) { next in
                next.mode = mode
                if mode == .custom, next.custom == nil {
                    next.custom = UnitRect(x: 0.25, y: 0.1, width: 0.5, height: 0.8)
                }
            }
        })) {
            ForEach(SoloMode.allCases, id: \.rawValue) { mode in Text(mode.title).tag(mode) }
        }
        .settingAnchor(tagged ? "When one window remains" : nil)
        .onHover { if $0 { inspect(Self.title) } }

        if !settings.learnSplits || !settings.splitFillsClosedGap {
            Caption("To arrange the last window after a close, turn on Learn from my adjustments and Fill the space when a window closes in Splits.")
        }
        if layout.mode == .custom {
            Caption("Resize and position a window, then choose Snap Front Window › Last Window › Use This Layout for This Display in the menu bar.")
        }

        DisclosureGroup(isExpanded: $expanded) {
            Toggle(Self.learning, isOn: toggle(\.learn, Self.learning))
                .disabled(!settings.learnSplits)
                .settingAnchor(tagged ? "Learn manual moves and resizes" : nil)
            Caption("Drag or resize the only window to remember its position for this app on this display. Saved apps take priority over the display default.")
            Toggle(Self.opening, isOn: toggle(\.restoreOnOpen, Self.opening))
                .disabled(!settings.learnSplits || !settings.splitTilesNewWindow)
                .settingAnchor(tagged ? "Apply when opening alone" : nil)
            if !settings.splitTilesNewWindow {
                Caption("Turn on Make room when a window opens in Splits to use this option.")
            } else {
                Caption("Also apply this layout when an app opens by itself or Tessera starts.")
            }
            ForEach(apps, id: \.self) { app in
                let name = ExcludedAppsPane.name(for: app)
                HStack {
                    Text(name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if effective.keepApps.contains(app) {
                        Text("Keep in place").font(.caption)
                    } else if let rect = effective.apps[app] {
                        Text("\(Int((rect.width * 100).rounded()))% × \(Int((rect.height * 100).rounded()))%")
                            .font(.caption).monospacedDigit()
                    }
                    Button("Forget") {
                        var next = model.settings
                        next.forgetSolo(app, on: display)
                        model.settings = next
                        inspect(Self.title)
                    }
                    .controlSize(.small)
                    .accessibilityLabel("Forget last-window preference for \(name)")
                }
            }
        } label: {
            HStack {
                Text("Last-window preferences")
                Spacer()
                if !apps.isEmpty {
                    Text(apps.count == 1 ? "1 app" : "\(apps.count) apps").foregroundStyle(.secondary).font(.caption)
                }
            }
        }
        .onChange(of: highlight, initial: true) { _, id in
            if let id, tagged, Self.anchors.contains(where: { id == "displays/" + $0 }) { expanded = true }
        }
    }
}

struct DisplaySoloPreview: View {
    let display: DisplayContext
    let layout: SoloLayout

    var body: some View {
        let screen = display.visibleFrame
        let usable = GridGeometry.usableFrame(screen, profile: display.profile)
        let before = CGRect(x: usable.minX, y: usable.minY, width: usable.width / 2, height: usable.height)
        let goal = layout.target(for: nil, current: before, usable: usable) ?? before
        VStack(alignment: .leading, spacing: 8) {
            SettingsEffectLayout(screen: screen, windows: [goal], labels: ["1"])
                .frame(height: 104)
                .accessibilityHidden(true)
            Text(layout.mode.title).font(.headline)
            Text("\(Int(goal.width.rounded())) × \(Int(goal.height.rounded())) pt · \(SettingsEffect.displayName(display))")
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            Caption("Display default for a window without an app preference.")
        }
    }
}
