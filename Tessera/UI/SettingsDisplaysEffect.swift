import SwiftUI
import TesseraCore

struct SettingsDisplaysEffect: View {
    let settings: TesseraSettings
    let anchor: String?
    let selectedKey: String?
    let displays: [DisplayContext]

    @Environment(\.settingsInspector) private var navigation
    @State private var localSampleCount = 3

    private var chosen: DisplayContext? { displays.first { $0.id.storageKey == selectedKey } ?? displays.first }

    private var showsAutomatic: Bool {
        ["Display profile", "New displays gap", "New displays padding", "Column limit"].contains(anchor) || sizingDetail != nil
    }

    private var portraitSample: Bool { anchor == "Minimum portrait row height" && chosen?.range.isPortrait != true }
    private var automaticPortrait: DisplayContext {
        let frame = CGRect(x: 0, y: 0, width: 1080, height: 2400)
        let range = SizingRule.range(for: frame.size, constants: settings.sizing)
        return DisplayContext(id: DisplayID(vendor: 0, model: 0, serial: 0, uuid: nil), visibleFrame: frame, range: range,
                              profile: .auto(range: range, gap: settings.defaultGap, padding: settings.defaultPadding))
    }

    private var sizingDetail: (title: String, value: Double, scale: Double)? {
        let sizing = settings.sizing
        switch anchor {
        case "Minimum column width": return ("Minimum column width", sizing.minColumnWidth, SettingsGeometryLimits.maxColumnWidth)
        case "Ideal column width": return ("Ideal column width", sizing.idealColumnWidth, SettingsGeometryLimits.maxColumnWidth)
        case "Maximum column width": return ("Maximum column width", sizing.maxColumnWidth, SettingsGeometryLimits.maxColumnWidth)
        case "Minimum portrait row height": return ("Minimum row height", sizing.minRowHeight, 1200)
        default: return nil
        }
    }

    var body: some View {
        if let anchor, DisplaySoloControls.anchors.contains(anchor), let chosen {
            DisplaySoloPreview(display: snapshot(chosen), layout: settings.soloLayout(on: chosen) ?? SoloLayout())
        } else if let anchor, DisplayGroupLayoutControls.previews(anchor) {
            if let chosen {
                DisplayGroupTilingPreview(display: snapshot(chosen), anchor: anchor, windowCount: sampleCount)
            } else {
                Caption("Connect a display to preview group tiling.")
            }
        } else {
            gridEffect
        }
    }

    private var sampleCount: Binding<Int> {
        Binding(get: { navigation?.groupTilingPreviewCount ?? localSampleCount }, set: { count in
            if let navigation { navigation.groupTilingPreviewCount = count }
            else { localSampleCount = count }
        })
    }

    private var gridEffect: some View {
        let current = chosen.map { snapshot($0) }
        let example = portraitSample ? automaticPortrait : showsAutomatic ? chosen.map { snapshot($0, automatic: true) } : current
        return VStack(alignment: .leading, spacing: 12) {
            if let example {
                if ["Gap", "New displays gap", "Padding", "New displays padding"].contains(anchor) {
                    let gap = anchor == "Gap" || anchor == "New displays gap"
                    DisplaySpacingDetail(spacing: gap ? example.profile.gap : example.profile.padding,
                                         showsGap: gap, portrait: example.range.isPortrait)
                }
                if let detail = sizingDetail {
                    DisplaySizingDetail(title: detail.title, value: detail.value, scale: detail.scale)
                }
                if anchor == "Column limit" {
                    columnLimit
                }
                if anchor == "Display profile", let current, isCustom(current) {
                    HStack(spacing: 8) {
                        tileSample(current, label: "Custom · \(current.profile.columns)")
                        Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
                        tileSample(example, label: "Automatic · \(example.profile.columns)")
                    }
                } else {
                    SettingsEffectCard {
                        tileSample(example, label: portraitSample ? "Example portrait display" : SettingsEffect.displayName(example))
                        if !portraitSample {
                            Text(isCustom(example) ? (example.profile.isUserOverride ? "Custom profile" : "Custom group tiling · automatic grid") : "Automatic profile")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            effect(example)
        }
    }

    private func isCustom(_ display: DisplayContext) -> Bool {
        display.profile.isUserOverride || display.profile.groupLayout != nil
    }

    private func tileSample(_ display: DisplayContext, label: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption.weight(.semibold))
            MiniGrid(display: display).frame(height: 94)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var columnLimit: some View {
        SettingsEffectCard {
            VStack(alignment: .leading, spacing: 6) {
                Text("Up to \(settings.sizing.maxColumns) columns or rows").font(.caption.weight(.semibold))
                HStack(spacing: 3) {
                    ForEach(0..<16) { index in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.accentColor.opacity(index < settings.sizing.maxColumns ? 0.7 : 0.12))
                            .frame(height: 14)
                    }
                }
                .accessibilityHidden(true)
            }
        }
    }

    private func snapshot(_ display: DisplayContext, automatic: Bool = false) -> DisplayContext {
        let range = SizingRule.range(for: display.visibleFrame.size, constants: settings.sizing)
        let override = automatic ? nil : display.id.storedProfile(in: settings.displayOverrides)
        let profile = DisplayProfile.resolved(stored: override, range: range, gap: settings.defaultGap,
                                              padding: settings.defaultPadding)
        return DisplayContext(id: display.id, frame: display.frame, visibleFrame: display.visibleFrame, range: range, profile: profile)
    }

    private func effect(_ display: DisplayContext?) -> SettingsEffect {
        let sizing = settings.sizing
        let summary: String
        var facts: [SettingsEffect.Fact] = []
        switch anchor {
        case "Display profile":
            if let chosen, chosen.id.storedProfile(in: settings.displayOverrides) != nil {
                summary = "Use Automatic resets the tiling preferences, Ring grid, gap and edge padding for this display."
            } else {
                summary = "This display already uses automatic layout and spacing."
            }
        case "Columns":
            summary = "Changes the number of rows on a portrait display or columns on a landscape display."
        case "Gap":
            summary = "Changes the space between neighbouring windows on this display."
        case "Padding":
            summary = "Changes the space between windows and this display's usable edges."
        case "New displays gap":
            summary = "The highlighted space separates adjacent windows."
            facts.append(.init("Default gap", points(settings.defaultGap)))
        case "New displays padding":
            summary = "The highlighted space separates a window from the display edge."
            facts.append(.init("Default padding", points(settings.defaultPadding)))
        case "Minimum column width":
            summary = "A larger minimum generally fits fewer columns or portrait rows."
            facts.append(.init("Minimum width", points(sizing.minColumnWidth)))
        case "Ideal column width":
            summary = "Tessera aims for this width when choosing the automatic count."
            facts.append(.init("Ideal width", points(sizing.idealColumnWidth)))
        case "Maximum column width":
            summary = "A smaller maximum can require more columns or portrait rows."
            facts.append(.init("Maximum width", points(sizing.maxColumnWidth)))
        case "Minimum portrait row height":
            summary = "Limits the number of rows that can fit on a portrait display."
            facts.append(.init("Minimum height", points(sizing.minRowHeight)))
        case "Column limit":
            summary = "Sets the upper limit for columns and portrait rows."
            facts.append(.init("Maximum count", sizing.maxColumns.formatted()))
        case "Restore Defaults":
            return SettingsEffect(summary: "Clears all display overrides and restores automatic sizing.",
                facts: [.init("After restoring", "8 pt gap, 8 pt padding and up to 8 columns or rows")])
        default:
            summary = "Tessera divides each display into columns, or into rows when the display is taller than it is wide."
        }
        if anchor == "Minimum portrait row height", portraitSample {
            facts.append(.init("Applies to", "Portrait displays"))
        } else if showsAutomatic, let chosen, isCustom(snapshot(chosen)), anchor != "Display profile" {
            facts.append(.init("Example", "Automatic profile. This display has custom settings."))
        }
        if let display {
            let count = display.profile.columns
            let range = display.range
            let amount = range.minCols == range.maxCols ? "\(count) · Fixed count" : "\(count) · \(range.minCols)–\(range.maxCols) fit"
            facts.append(.init(range.isPortrait ? "Rows" : "Columns", amount))
            if anchor != "New displays gap" { facts.append(.init("Gap", points(display.profile.gap))) }
            if anchor != "New displays padding" { facts.append(.init("Edge padding", points(display.profile.padding))) }
        } else {
            facts.append(.init("Connected displays", "None detected"))
        }
        return SettingsEffect(summary: summary, facts: facts)
    }

    private func points(_ value: Double) -> String { SettingsEffect.number(value, unit: "pt") }
}
