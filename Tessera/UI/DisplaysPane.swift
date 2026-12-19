import SwiftUI
import TesseraCore

struct DisplaysPane: View {
    @Bindable var model: SettingsModel
    let displays: [DisplayContext]
    @Environment(\.settingsHighlight) private var highlight
    @State private var sizingExpanded = false

    private static let sizingAnchors: Set<String> = [
        "Minimum column width", "Ideal column width", "Maximum column width",
        "Minimum portrait row height", "Column limit",
    ]

    var body: some View {
        Form {
            if displays.isEmpty {
                Section { Caption("No displays detected yet.") }
            }
            let names = SplitLabel.numbered(displays.map(DisplayRow.screenName(of:)))
            ForEach(Array(displays.enumerated()), id: \.element.id) { index, display in
                // Only the first display's rows are search targets, so each result has one row to scroll to.
                DisplayRow(model: model, display: display, name: names[index], tagged: display.id == displays.first?.id)
            }

            Section {
                SliderRow(title: "Gap", value: $model.settings.defaultGap, range: 0...40, anchor: "New displays gap")
                SliderRow(title: "Padding", value: $model.settings.defaultPadding, range: 0...40, anchor: "New displays padding")
            } header: {
                InfoHeader("Automatic spacing", info: "Applies to new and connected displays using automatic settings. Gap separates windows. Padding leaves space at screen edges.")
            }

            Section {
                DisclosureGroup(isExpanded: $sizingExpanded) {
                    sizingControls
                } label: {
                    HStack {
                        Text("Automatic column sizing")
                        Spacer()
                        Text("\(Int(model.settings.sizing.minColumnWidth))–\(Int(model.settings.sizing.maxColumnWidth)) pt · ≤\(model.settings.sizing.maxColumns)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            } header: {
                InfoHeader("Column sizing", info: "Sets how Tessera chooses automatic columns for displays without custom settings. Minimum ≤ ideal ≤ maximum.")
            }

            ResetSection(changes: "Clears all saved display overrides (\(model.settings.displayOverrides.count)), including disconnected displays. Resets last-window layouts, sizing and spacing.") {
                var next = model.settings
                next.displayOverrides = [:]
                next.soloLayouts = nil
                next.sizing = .default
                next.defaultGap = TesseraSettings.defaults.defaultGap
                next.defaultPadding = TesseraSettings.defaults.defaultPadding
                model.settings = next
            }
        }
        .formStyle(.grouped)
        .onChange(of: highlight, initial: true) { _, id in
            if let id, Self.sizingAnchors.contains(where: { id == "displays/\($0)" }) { sizingExpanded = true }
        }
    }

    @ViewBuilder private var sizingControls: some View {
        let s = $model.settings.sizing
        let v = model.settings.sizing
        SliderRow(title: "Minimum column width", value: s.minColumnWidth, range: min(200, v.idealColumnWidth)...v.idealColumnWidth, step: 8)
        SliderRow(
            title: "Ideal column width", value: s.idealColumnWidth,
            range: v.minColumnWidth...v.maxColumnWidth, step: 8
        )
        SliderRow(title: "Maximum column width", value: s.maxColumnWidth, range: v.idealColumnWidth...SettingsGeometryLimits.maxColumnWidth, step: 8)
        SliderRow(title: "Minimum portrait row height", value: s.minRowHeight, range: 200...1200, step: 8)
        StepperRow(title: "Column limit", value: s.maxColumns, range: 1...16)
    }
}

private struct DisplayRow: View {
    @Bindable var model: SettingsModel
    @Environment(\.settingsInspector) private var inspector
    let display: DisplayContext
    /// The display's name, numbered when another connected display shares it.
    let name: String
    /// Whether this display's rows carry the search anchors.
    let tagged: Bool

    private var key: String { display.id.storageKey }
    private var canSaveProfile: Bool { !display.id.hasTransientStorageKey }
    private var override: DisplayProfile? { display.id.storedProfile(in: model.settings.displayOverrides) }
    private var range: ColumnRange { display.range }

    /// The override if one exists, otherwise what the automatic rule gives.
    /// Clamped like snapping does, so the pane never shows a column count the display can't use.
    private var profile: DisplayProfile {
        DisplayProfile.resolved(stored: override, range: range, gap: model.settings.defaultGap,
                                padding: model.settings.defaultPadding)
    }

    static func screenName(of display: DisplayContext) -> String {
        let center = CGPoint(x: display.visibleFrame.midX, y: display.visibleFrame.midY)
        return NSScreen.screens.first { $0.frame.contains(center) }?.localizedName ?? "Display"
    }

    var body: some View {
        Section {
            VStack(spacing: 6) {
                MiniGrid(display: DisplayContext(
                    id: display.id, visibleFrame: display.visibleFrame, range: range, profile: profile
                ))
                .frame(height: 96)
                Text("\(Int(display.visibleFrame.width)) × \(Int(display.visibleFrame.height)) pt usable · \(profile.columns) \(range.isPortrait ? "rows" : "columns")\(profile.isUserOverride ? "" : " (automatic)")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)

            StepperRow(title: range.isPortrait ? "Rows" : "Columns", value: binding(\.columns, anchor: "Columns"),
                       range: range.minCols...range.maxCols, anchor: tagged ? "Columns" : nil)
                .onHover { if $0 { inspect("Columns") } }
                .disabled(!canSaveProfile || range.minCols == range.maxCols)
            SliderRow(title: "Gap", value: binding(\.gap, anchor: "Gap"), range: 0...40, anchor: tagged ? "Gap" : nil)
                .onHover { if $0 { inspect("Gap") } }
                .disabled(!canSaveProfile)
            SliderRow(title: "Padding", value: binding(\.padding, anchor: "Padding"), range: 0...40, anchor: tagged ? "Padding" : nil)
                .onHover { if $0 { inspect("Padding") } }
                .disabled(!canSaveProfile)
            DisplaySoloControls(model: model, display: display, tagged: tagged, inspect: inspect)
                .disabled(!canSaveProfile)
            DisplayGroupLayoutControls(
                display: DisplayContext(id: display.id, frame: display.frame, visibleFrame: display.visibleFrame,
                                        range: range, profile: profile),
                layout: groupLayoutBinding, portrait: range.isPortrait, tagged: tagged, inspect: inspect)
                .disabled(!canSaveProfile)
        } header: {
            HStack {
                Text(name)
                Spacer()
                if override != nil {
                    Button("Use Automatic") {
                        inspector?.displayKey = key
                        inspector?.inspect("Display profile", in: "displays")
                        model.settings.displayOverrides[key] = nil
                    }
                        .settingAnchor(tagged ? "Display profile" : nil)
                        .controlSize(.small)
                        .accessibilityLabel("Use automatic settings for \(name)")
                        .help("Restore automatic layout and spacing for this display")
                } else if tagged {
                    Text("Already automatic")
                        .font(.caption).foregroundStyle(.secondary)
                        .settingAnchor("Display profile")
                }
            }
        } footer: {
            Footer(!canSaveProfile ? "This display uses automatic settings because macOS can’t tell identical displays apart."
                : range.minCols == range.maxCols
                ? "Fits exactly \(range.minCols) \(range.isPortrait ? "rows" : "columns")."
                : override == nil
                    ? "Automatic: \(range.minCols) to \(range.maxCols) \(range.isPortrait ? "rows" : "columns") fit. Changes here are remembered for this display."
                    : "Your settings. \(range.minCols) to \(range.maxCols) \(range.isPortrait ? "rows" : "columns") fit.")
        }
        .onHover { over in if over { inspector?.displayKey = key } }
    }

    private var groupLayoutBinding: Binding<GroupLayoutSettings> {
        Binding(
            get: { profile.groupLayout ?? .defaults },
            set: { layout in
                guard canSaveProfile else { return }
                var updated = profile
                updated.groupLayout = layout == .defaults ? nil : layout
                model.settings.displayOverrides[key] = updated.isUserOverride || updated.groupLayout != nil ? updated : nil
            }
        )
    }

    private func inspect(_ anchor: String) {
        inspector?.displayKey = key
        inspector?.inspect(anchor, in: "displays")
    }

    private func binding<T>(_ field: WritableKeyPath<DisplayProfile, T>, anchor: String) -> Binding<T> {
        Binding(
            get: { profile[keyPath: field] },
            set: { newValue in
                guard canSaveProfile else { return }
                inspect(anchor)
                var p = profile
                p[keyPath: field] = newValue
                p.isUserOverride = true
                model.settings.displayOverrides[key] = p
            }
        )
    }
}

/// Scaled-down drawing of a display and its columns.
struct MiniGrid: View {
    let display: DisplayContext

    var body: some View {
        Canvas { context, size in
            let visible = display.visibleFrame
            guard visible.width > 0, visible.height > 0 else { return }
            let scale = min(size.width / visible.width, size.height / visible.height)
            let origin = CGPoint(
                x: (size.width - visible.width * scale) / 2, y: (size.height - visible.height * scale) / 2
            )
            // AppKit y-up -> Canvas y-down.
            func map(_ r: CGRect) -> CGRect {
                CGRect(
                    x: origin.x + (r.minX - visible.minX) * scale, y: origin.y + (visible.maxY - r.maxY) * scale,
                    width: r.width * scale, height: r.height * scale
                )
            }
            context.fill(Path(roundedRect: map(visible), cornerRadius: 4), with: .color(.secondary.opacity(0.15)))
            for c in 0..<max(1, display.profile.columns) {
                let cell = map(GridGeometry.frame(for: ColumnSpan(columns: c...c, band: .full), display: display))
                context.fill(Path(roundedRect: cell, cornerRadius: 2), with: .color(.accentColor.opacity(0.4)))
                if cell.width > 18, cell.height > 14 {
                    context.draw(
                        Text("\(c + 1)").font(.caption2.weight(.medium).monospacedDigit()).foregroundStyle(.primary.opacity(0.7)),
                        at: CGPoint(x: cell.midX, y: cell.midY)
                    )
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Grid preview, \(display.profile.columns) \(display.range.isPortrait ? "rows" : "columns")")
    }
}

#Preview {
    let id = DisplayID(vendor: 1, model: 2, serial: 3, uuid: nil)
    let range = ColumnRange(minCols: 3, maxCols: 6, defaultCols: 5, maxRows: 2, isPortrait: false)
    let display = DisplayContext(
        id: id, visibleFrame: CGRect(x: 0, y: 0, width: 3840, height: 1047), range: range,
        profile: DisplayProfile(columns: 5)
    )
    return DisplaysPane(model: SettingsModel(), displays: [display])
}
