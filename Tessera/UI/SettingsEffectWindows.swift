import SwiftUI
import TesseraCore

struct SettingsDisplaysEffect: View {
    let settings: TesseraSettings
    let anchor: String?
    let selectedKey: String?
    let displays: [DisplayContext]

    private var chosen: DisplayContext? { displays.first { $0.id.storageKey == selectedKey } ?? displays.first }

    var body: some View {
        let example = chosen.map { snapshot($0, automatic: showsAutomatic) }
        VStack(alignment: .leading, spacing: 14) {
            if let example {
                SettingsEffectCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(SettingsEffect.displayName(example))
                            .font(.callout.weight(.medium))
                        MiniGrid(display: example).frame(height: 105)
                        Text(showsAutomatic ? "Automatic profile example" : example.profile.isUserOverride ? "Custom profile" : "Automatic profile")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            effect(example)
        }
    }

    private var showsAutomatic: Bool { ["Display profile", "New displays gap", "New displays padding"].contains(anchor) }

    private func snapshot(_ display: DisplayContext, automatic: Bool = false) -> DisplayContext {
        let range = SizingRule.range(for: display.visibleFrame.size, constants: settings.sizing)
        let override = automatic ? nil : display.id.storedProfile(in: settings.displayOverrides)
        var profile = override?.clamped(to: range) ?? .auto(range: range, gap: settings.defaultGap, padding: settings.defaultPadding)
        profile.isUserOverride = override != nil
        return DisplayContext(id: display.id, frame: display.frame, visibleFrame: display.visibleFrame, range: range, profile: profile)
    }

    private func effect(_ display: DisplayContext?) -> SettingsEffect {
        let sizing = settings.sizing
        let summary: String
        var facts: [SettingsEffect.Fact] = []
        switch anchor {
        case "Display profile":
            summary = "Use Automatic removes the custom count, gap and edge padding for this display."
        case "Columns":
            summary = "Changes the number of rows on a portrait display or columns on a landscape display."
        case "Gap":
            summary = "Changes the space between neighbouring windows on this display."
        case "Padding":
            summary = "Changes the space between windows and this display's usable edges."
        case "New displays gap":
            summary = "Changes the gap on displays that use an automatic profile."
            facts.append(.init("Default gap", points(settings.defaultGap)))
        case "New displays padding":
            summary = "Changes the edge padding on displays that use an automatic profile."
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

struct SettingsSplitsEffect: View {
    let settings: TesseraSettings
    let anchor: String?
    let displays: [DisplayContext]

    private var learning: Bool { settings.learnSplits }
    private var closes: Bool { learning && settings.splitFillsClosedGap }
    private var opens: Bool { learning && settings.splitTilesNewWindow }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if anchor == "Include covered windows when tiling" {
                coveredWindowsComparison
            } else if ["Learned splits", "Forget All…"].contains(anchor), let latest = settings.learnedSplits.last {
                learnedSample(latest)
            } else if ["Restore last order", "Empty space when order changes"].contains(anchor) {
                orderComparison
            } else if anchor != "Restore Defaults" {
                comparison
            }
            effect
        }
    }

    private var gapPosition: String {
        settings.splitGapPlacement == .staysInPlace ? "Stays in place" : "Follows its neighbour"
    }

    private var effect: SettingsEffect {
        switch anchor {
        case "Include covered windows when tiling":
            SettingsEffect(summary: "Manual tiling can include windows fully behind other windows on the same display and Space.",
                facts: [.init("Include covered windows", SettingsEffect.onOff(settings.tileIncludesCoveredWindows))])
        case "Learn from my adjustments":
            SettingsEffect(summary: "Tessera remembers hand-adjusted tiled layouts for these apps and this display.",
                facts: [.init("Learning", SettingsEffect.onOff(learning))])
        case "Resize neighbours to fill the display":
            SettingsEffect(summary: "Windows next to a resized or moved tiled window follow its edges to fill the display.",
                facts: [.init("Neighbour resizing", learning ? SettingsEffect.onOff(settings.splitReflowsNeighbours) : "Learning off")])
        case "Fill the space when a window closes":
            SettingsEffect(summary: "The remaining tiled windows can fill the space left by a closing window.",
                facts: [.init("Fill closed gaps", learning ? SettingsEffect.onOff(settings.splitFillsClosedGap) : "Learning off")])
        case "When a window is minimised":
            closingEffect(settings.splitOnMinimise, event: "minimised")
        case "When a window closes but its app keeps running":
            closingEffect(settings.splitOnCloseKeepsRunning, event: "closed while its app remains open")
        case "Make room when a window opens":
            SettingsEffect(summary: "A new eligible window joins the layout. Tessera uses a saved split or equal shares.",
                facts: [.init("Make room", learning ? SettingsEffect.onOff(settings.splitTilesNewWindow) : "Learning off"),
                        .init("Scope", scope)])
        case "Make room on":
            SettingsEffect(summary: "Chooses which displays accept a window into an automatic layout.",
                facts: [.init("Scope", opens ? scope : "\(scope) · Make room off")])
        case "Wait before tiling a new app":
            SettingsEffect(summary: "Brief windows can close before equal-share tiling starts. A remembered split applies immediately.",
                facts: [.init("Wait without a saved split", opens ? wait : "\(wait) · Make room off")])
        case "Restore last order":
            SettingsEffect(summary: "A learned split can put apps back in the order you arranged them.",
                facts: [.init("Window order", settings.splitRestoresOrder ? "Last learned order" : "Current order")])
        case "Empty space when order changes":
            SettingsEffect(summary: "When the app order changes, Tessera places the empty space from the learned split.",
                facts: [.init("Empty space", settings.splitRestoresOrder ? "\(gapPosition) · Last order restored" : gapPosition)])
        case "Learned splits":
            SettingsEffect(summary: "Manage the arrangements Tessera remembers for each display.",
                facts: [.init("Saved layouts", savedCount)])
        case "Forget All…":
            SettingsEffect(summary: "After confirmation, Tessera forgets every learned layout. Tile All Windows uses equal shares again.",
                facts: [.init("Saved layouts", savedCount)])
        case "Restore Defaults":
            SettingsEffect(summary: "Restores Tessera's split behaviour and keeps your learned layouts.",
                facts: [.init("Layouts kept", savedCount)])
        default:
            SettingsEffect(summary: "Tessera can remember window arrangements and use them when a tiled group changes.",
                facts: [.init("Learning", SettingsEffect.onOff(learning)), .init("Saved layouts", savedCount)])
        }
    }

    private func closingEffect(_ action: SplitMinimiseAction, event: String) -> SettingsEffect {
        SettingsEffect(summary: "Applies when a tiled window is \(event).",
            facts: [.init("Remaining windows", closes ? (action == .retile ? "Re-tile" : "Leave the space empty") : "Fill closed gaps off")])
    }

    private var savedCount: String { settings.learnedSplits.count.formatted() }

    private var wait: String {
        let seconds = settings.splitNewWindowWaitSeconds
        return seconds == 0 ? "Immediate" : SettingsEffect.count(seconds, one: "second", many: "seconds")
    }

    private var scope: String {
        switch settings.splitNewWindowScope {
        case .tiledDisplays: "Displays already tiled"
        case .rememberedSplits: "Tiled displays and saved app groups"
        case .everyDisplay: "Every display"
        }
    }

    private func learnedSample(_ split: LearnedSplit) -> some View {
        let display = displays.first { $0.id.storageKey == split.key.display }
        let screen = display?.visibleFrame ?? CGRect(x: 0, y: 0, width: 160, height: 100)
        let usable = display.map { GridGeometry.usableFrame(screen, profile: $0.profile) } ?? screen
        let windows = split.slots.map { $0.rect.absolute(in: usable) }
        let name = display.map(SettingsEffect.displayName) ?? "Disconnected display"
        return SettingsEffectCard {
            VStack(alignment: .leading, spacing: 4) {
                SettingsEffectLayout(screen: screen, windows: windows)
                    .frame(height: 95)
                    .accessibilityHidden(true)
                Text("Last saved layout · \(name)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var comparison: some View {
        let screen = CGRect(x: 0, y: 0, width: 160, height: 100)
        let range = ColumnRange(minCols: 1, maxCols: 4, defaultCols: 2, maxRows: 1, isPortrait: false)
        let display = DisplayContext(id: DisplayID(vendor: 0, model: 0, serial: 0, uuid: nil), visibleFrame: screen,
                                     range: range, profile: DisplayProfile(columns: 2, gap: 4, padding: 5))
        let pair = GridGeometry.tiles(2, display: display)
        let result = sampleResult(pair: pair, display: display)
        return SettingsEffectCard {
            HStack(spacing: 7) {
                sample("Before", screen: screen, windows: pair)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                sample(result.title, screen: screen, windows: result.windows)
            }
            .accessibilityHidden(true)
        }
    }

    private var coveredWindowsComparison: some View {
        let screen = CGRect(x: 0, y: 0, width: 160, height: 100)
        let front = CGRect(x: 22, y: 17, width: 116, height: 66)
        let behind = front.insetBy(dx: 12, dy: 9)
        let tiled = settings.tileIncludesCoveredWindows
            ? [CGRect(x: 5, y: 5, width: 72, height: 90), CGRect(x: 83, y: 5, width: 72, height: 90)]
            : [screen.insetBy(dx: 5, dy: 5)]
        return SettingsEffectCard {
            HStack(spacing: 7) {
                sample("Before", screen: screen, windows: [behind, front])
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                sample(settings.tileIncludesCoveredWindows ? "2 windows tiled" : "1 window tiled", screen: screen, windows: tiled)
            }
            .accessibilityHidden(true)
        }
    }

    private var orderComparison: some View {
        let screen = CGRect(x: 0, y: 0, width: 160, height: 100)
        let split = LearnedSplit(key: SplitKey(display: "", bundleIDs: ["A", "B"]), slots: [
            Slot(bundleID: "A", rect: UnitRect(x: 0, y: 0.1, width: 0.38, height: 0.8)),
            Slot(bundleID: "B", rect: UnitRect(x: 0.60, y: 0.1, width: 0.40, height: 0.8))
        ], updated: .distantPast)
        let before = [CGRect(x: 82, y: 10, width: 77, height: 80), CGRect(x: 0, y: 10, width: 77, height: 80)]
        let current = [("A" as String?, before[0]), ("B" as String?, before[1])]
        let after = SplitApplier.frames(for: split, windows: current, usable: screen, portrait: false,
                                        restoresOrder: settings.splitRestoresOrder, gapPlacement: settings.splitGapPlacement) ?? before
        return SettingsEffectCard {
            HStack(spacing: 7) {
                sample("Current", screen: screen, windows: before, labels: ["A", "B"])
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                sample("After", screen: screen, windows: after, labels: ["A", "B"])
            }
            .accessibilityHidden(true)
        }
    }

    private func sample(_ title: String, screen: CGRect, windows: [CGRect], labels: [String] = []) -> some View {
        VStack(spacing: 4) {
            SettingsEffectLayout(screen: screen, windows: windows, labels: labels).frame(height: 48)
            Text(title).font(.caption2)
        }
        .frame(maxWidth: .infinity)
    }

    private func sampleResult(pair: [CGRect], display: DisplayContext) -> (title: String, windows: [CGRect]) {
        switch anchor {
        case "Make room when a window opens", "Make room on", "Wait before tiling a new app":
            return ("Window opens", opens ? GridGeometry.tiles(3, display: display) : pair)
        case "Resize neighbours to fill the display", "Learn from my adjustments":
            let shift: CGFloat = 24
            let resized = CGRect(x: pair[0].minX, y: pair[0].minY, width: pair[0].width - shift, height: pair[0].height)
            let neighbour = CGRect(x: pair[1].minX - shift, y: pair[1].minY, width: pair[1].width + shift, height: pair[1].height)
            return ("Window resized", [resized, learning && settings.splitReflowsNeighbours ? neighbour : pair[1]])
        default:
            let fills = switch anchor {
            case "When a window is minimised": settings.minimiseFillsGap
            case "When a window closes but its app keeps running": closes && settings.splitOnCloseKeepsRunning == .retile
            default: closes
            }
            return (anchor == "When a window is minimised" ? "Window minimised" : "Window closes",
                    fills ? GridGeometry.tiles(1, display: display) : [pair[0]])
        }
    }
}
