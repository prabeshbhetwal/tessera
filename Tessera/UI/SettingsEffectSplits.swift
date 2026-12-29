import SwiftUI
import TesseraCore

struct SettingsSplitsEffect: View {
    let settings: TesseraSettings
    let anchor: String?
    let displays: [DisplayContext]
    var expanded = false

    static let screen = CGRect(x: 0, y: 0, width: 1_000, height: 570)
    static let display = DisplayContext(
        id: DisplayID(vendor: 0, model: 0, serial: 0, uuid: nil), visibleFrame: screen,
        range: ColumnRange(minCols: 1, maxCols: 4, defaultCols: 3, maxRows: 1, isPortrait: false),
        profile: DisplayProfile(columns: 3, gap: 20, padding: 30))

    var learning: Bool { settings.learnSplits }
    var fills: Bool { learning && settings.splitFillsClosedGap }
    var opens: Bool { learning && settings.splitTilesNewWindow }
    var reflows: Bool { learning && settings.splitReflowsNeighbours }
    var rebalancesOnSnap: Bool { learning && settings.splitRebalancesOnSnap }
    var learnsFromSnaps: Bool { rebalancesOnSnap && settings.splitLearnsFromSnaps }
    var pair: [CGRect] { GridGeometry.tiles(2, display: Self.display) }
    var diagramHeight: CGFloat { expanded ? 105 : 56 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch anchor {
            case "Restore last order", "Empty space when order changes":
                SplitOrderComparison(settings: settings, comparesGaps: anchor == "Empty space when order changes",
                                     diagramHeight: expanded ? 112 : 60)
            case "Include covered windows when tiling": coveredComparison
            case "Learn from my adjustments": learningComparison
            case "Resize neighbours to fill the display": reflowComparison
            case "Drag a tiled window onto another to swap them": swapComparison
            case "Rebalance neighbours after snapping": snapRebalanceComparison
            case "Rebalance on": snapRebalanceScopeComparison
            case "Learn splits from Ring and shortcut snaps": snapLearnComparison
            case "When a corner window closes": cornerCloseComparison
            case "Make room on": openingScope
            case "Make room when a window opens", "Wait before tiling a new app": openingComparison
            case "When a new window won’t fit in a row": overflowComparison
            case "Snap back immediately when a layout won’t fit": rollbackComparison
            case "Learned splits", "Forget All…":
                if let latest = settings.learnedSplits.max(by: { $0.updated < $1.updated }) { learnedSample(latest) }
            case "Named layouts": layoutSample
            case "Restore desk", "Remember where windows settle": deskComparison
            case "Restore Defaults": EmptyView()
            default: closingComparison
            }
            effect
        }
    }

    private var effect: SettingsEffect {
        switch anchor {
        case "Include covered windows when tiling":
            SettingsEffect(summary: "A covers B on this display and Space. Tile All Windows and Tile Evenly move B only when this option is on.")
        case "Learn from my adjustments":
            SettingsEffect(summary: "Tessera can save the adjusted sizes of these tiled apps for the next time they share this display.")
        case "Resize neighbours to fill the display":
            SettingsEffect(summary: reflows ? "After you drag a tiled edge, the window beside it follows."
                : learning ? "The window beside the dragged edge stays put." : "Turn on learning to let neighbours follow the dragged edge.")
        case "Drag a tiled window onto another to swap them":
            SettingsEffect(summary: settings.dragSwapsWindows ? "Drop A on B and each takes the other’s place. Undo puts both back."
                : "A stays where you drop it, over B.")
        case "Rebalance neighbours after snapping":
            snapRebalanceEffect
        case "Rebalance on":
            snapRebalanceScopeEffect
        case "Learn splits from Ring and shortcut snaps":
            snapLearnEffect
        case "When a corner window closes":
            cornerCloseEffect
        case "Fill the space when a window closes":
            SettingsEffect(summary: "This example closes B’s app. Tessera can use a saved layout for the remaining apps or grow a neighbour into the gap.")
        case "When a window is minimised":
            SettingsEffect(summary: closingSummary(retile: settings.minimiseFillsGap, action: "minimise"))
        case "When a window closes but its app keeps running":
            SettingsEffect(summary: closingSummary(retile: fills && settings.splitOnCloseKeepsRunning == .retile, action: "close"))
        case "Make room when a window opens":
            SettingsEffect(summary: opens ? "C can join the tiled group. Tessera uses a saved split first. The example shows the default on a display that fits three columns."
                : learning ? "C stays where its app opened it." : "Turn on learning to let new windows join automatically.")
        case "Make room on":
            SettingsEffect(summary: opens ? "Compare three scenarios for an eligible new app."
                : openingPrerequisite,
                facts: [.init(opens ? "Scope" : "Saved scope", scope)])
        case "Wait before tiling a new app":
            SettingsEffect(summary: opens ? "An app that closes during the wait leaves the group alone. A saved split skips the extra wait."
                : openingPrerequisite,
                facts: [.init(opens ? "Default layout wait" : "Saved wait", wait)])
        case "When a new window won’t fit in a row":
            SettingsEffect(
                summary: !opens ? openingPrerequisite
                    : settings.splitJoinOverflowAction == .arrangeInGrid
                        ? "When an app’s minimum width prevents another column from fitting, Tessera arranges the group in a multi-row grid if the display allows one."
                        : "When an app’s minimum width prevents another column from fitting, Tessera rolls back cleanly once and keeps the existing group intact.",
                facts: [.init(opens ? "Overflow" : "Saved choice", overflowChoice)])
        case "Snap back immediately when a layout won’t fit":
            SettingsEffect(
                summary: instantRollback
                    ? "When a group layout cannot fit, windows snap back immediately instead of gliding back."
                    : "When a group layout cannot fit, windows glide back using your snap speed.",
                facts: [.init("Rollback", rollbackSpeed)])
        case "Restore last order":
            SettingsEffect(summary: settings.splitRestoresOrder ? "A and B return to their saved slots, including the gap."
                : "Saved rows and portrait columns keep the current order and each app’s saved size. Other layouts return to their saved slots.")
        case "Empty space when order changes":
            SettingsEffect(summary: "In a saved row, a gap can stay between positions or travel with the window it followed. The same rule applies to stacked columns on portrait displays.")
        case "Learned splits":
            SettingsEffect(summary: settings.learnedSplits.isEmpty ? "Adjust tiled windows by hand or choose Remember Split to save a layout."
                : "Tessera remembers arrangements separately for each display.",
                facts: [.init("Saved layouts", savedCount)])
        case "Forget All…":
            SettingsEffect(summary: "After confirmation, Tessera forgets every learned layout. Tile All Windows chooses a layout the next time it runs.",
                facts: [.init("Saved layouts", savedCount)])
        case "Named layouts", "Restore desk", "Remember where windows settle": layoutEffect
        case "Restore Defaults":
            SettingsEffect(summary: "Restores Tessera’s split behaviour and keeps your learned splits and named layouts.",
                facts: kept)
        default:
            SettingsEffect(summary: "Tessera can remember a tiled layout and make room when its group changes.",
                facts: [.init("Learning", SettingsEffect.onOff(learning)), .init("Saved layouts", savedCount)])
        }
    }

    private func closingSummary(retile: Bool, action: String) -> String {
        if !fills { return "Turn on learning and closed-gap filling to let the group recover when you \(action) B." }
        return retile ? "When you \(action) B, A can grow into the released space."
            : "When you \(action) B, A keeps its size and B’s space remains available."
    }

    private var savedCount: String { settings.learnedSplits.count.formatted() }

    private var openingPrerequisite: String {
        learning ? "Turn on Make room when a window opens to apply this setting."
            : "Turn on Learn from my adjustments and Make room when a window opens to apply this setting."
    }

    private var wait: String {
        let seconds = settings.splitNewWindowWaitSeconds
        return seconds == 0 ? "No extra wait" : SettingsEffect.count(seconds, one: "second", many: "seconds")
    }

    private var scope: String {
        switch settings.splitNewWindowScope {
        case .tiledDisplays: "Displays already tiled"
        case .rememberedSplits: "Tiled displays and saved app groups"
        case .everyDisplay: "Every display"
        }
    }

    private var overflowChoice: String {
        settings.splitJoinOverflowAction == .arrangeInGrid ? "Arrange in a grid" : "Keep the group intact"
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var instantRollback: Bool { reduceMotion || settings.splitInstantRollback || settings.snapSeconds == 0 }

    private var rollbackSpeed: String {
        if reduceMotion { return "Instant (Reduce Motion)" }
        if settings.splitInstantRollback { return "Immediate" }
        return settings.snapSeconds == 0 ? "Instant (snap speed)" : String(format: "%.2f s glide", settings.snapSeconds)
    }

    private var reflowComparison: some View {
        let before = pair
        var dragged = before
        dragged[0].size.width -= 180
        let usable = GridGeometry.usableFrame(Self.screen, profile: Self.display.profile)
        let frames = reflows ? SplitReflow.frames(before: before, after: dragged, usable: usable,
                                                  gap: Self.display.profile.gap) ?? dragged : dragged
        return comparison("Before drag", before, ["A", "B"], reflows ? "B follows" : "B stays put", frames, ["A", "B"])
    }

    private var learningComparison: some View {
        let usable = GridGeometry.usableFrame(Self.screen, profile: Self.display.profile)
        let adjusted = [CGRect(x: 30, y: 30, width: 570, height: 510), CGRect(x: 620, y: 30, width: 350, height: 510)]
        let windows = zip(["A", "B"], adjusted).map { (Optional($0), $1) }
        let saved = (try? SplitLearner.learn(windows, usable: usable, gap: Self.display.profile.gap).get())?.map {
            $0.rect.absolute(in: usable)
        } ?? []
        return comparison("Adjusted by hand", adjusted, ["A", "B"], learning ? "Layout remembered" : "Nothing saved",
                          learning ? saved : [], ["A", "B"])
    }

    private var closingComparison: some View {
        let before = pair
        let retile = switch anchor {
        case "When a window is minimised": settings.minimiseFillsGap
        case "When a window closes but its app keeps running": fills && settings.splitOnCloseKeepsRunning == .retile
        default: fills
        }
        let result = retile ? SplitFill.frames(filling: [before[1]], frames: [before[0]], gap: Self.display.profile.gap) ?? [before[0]]
            : [before[0]]
        return comparison("A and B tiled", before, ["A", "B"], retile ? "A fills the gap" : "Gap stays open",
                          result, ["A"], emptySpace: retile ? nil : before[1])
    }

    private var coveredComparison: some View {
        let front = CGRect(x: 115, y: 66, width: 770, height: 438)
        let behind = front.insetBy(dx: 125, dy: 75)
        let tiles = GridGeometry.tiles(settings.tileIncludesCoveredWindows ? 2 : 1, display: Self.display)
        return comparison("B behind A", [front], ["A"], settings.tileIncludesCoveredWindows ? "A and B tiled" : "Only A tiled",
                          tiles, settings.tileIncludesCoveredWindows ? ["A", "B"] : ["A"], covered: behind)
    }

    private var openingComparison: some View {
        let arrives = pair + [CGRect(x: 345, y: 325, width: 310, height: 200)]
        let title = anchor == "Wait before tiling a new app" && settings.splitNewWindowWaitSeconds > 0
            ? "After \(settings.splitNewWindowWaitSeconds) s" : "C joins the split"
        return comparison("C opens", arrives, ["A", "B", "C"], opens ? title : "C stays separate",
                          opens ? GridGeometry.tiles(3, display: Self.display) : arrives, ["A", "B", "C"])
    }

    private var overflowComparison: some View {
        let row = GridGeometry.tiles(3, display: Self.display)
        let wide = CGRect(x: 640, y: 80, width: 330, height: 410)
        let grid = [
            CGRect(x: 30, y: 295, width: 460, height: 245), CGRect(x: 510, y: 295, width: 460, height: 245),
            CGRect(x: 30, y: 30, width: 460, height: 245), CGRect(x: 510, y: 30, width: 460, height: 245),
        ]
        let arrange = opens && settings.splitJoinOverflowAction == .arrangeInGrid
        return comparison("Row won’t fit", row + [wide], ["A", "B", "C", "D"],
                          arrange ? "Arranged in a grid" : "Group stays intact",
                          arrange ? grid : row + [wide], ["A", "B", "C", "D"])
    }

    private var rollbackComparison: some View {
        var attempted = pair
        attempted[0].size.width += 150
        return comparison("A overlaps B", attempted, ["A", "B"],
                          instantRollback ? "Back at once" : "Glides back", pair, ["A", "B"])
    }

    private enum OpeningScene: String, CaseIterable {
        case tiled = "Already tiled"
        case saved = "Untiled, saved split"
        case unsaved = "Untiled, no saved split"
    }

    private var openingScope: some View {
        SettingsEffectCard {
            VStack(spacing: 6) {
                ForEach(OpeningScene.allCases, id: \.self) { scene in
                    let result = arrival(on: scene)
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(scene.rawValue).font(.caption.weight(.semibold))
                            Text(result.tiled ? "C joins" : "C stays separate").font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        SplitPreviewDiagram(screen: Self.screen, windows: result.frames, labels: result.labels)
                            .frame(maxWidth: .infinity)
                    }
                    .frame(height: expanded ? 86 : 49)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func arrival(on scene: OpeningScene) -> (frames: [CGRect], labels: [String], tiled: Bool) {
        let tiled = scene == .tiled
        let existing = tiled ? pair : [CGRect(x: 90, y: 40, width: 520, height: 420)]
        let newcomer = CGRect(x: 535, y: 92, width: 420, height: 399)
        let labels = tiled ? ["A", "B", "C"] : ["A", "C"]
        let count = labels.count
        let facts = JoinFacts(scope: settings.splitNewWindowScope, startsGroups: true, watched: tiled ? 2 : 0,
                              present: tiled ? 2 : 0, found: count, joined: 1, apps: count, maxColumns: 3,
                              hasLearnedSplit: scene == .saved)
        guard opens, case .tile = JoinDecision.decide(facts) else { return (existing + [newcomer], labels, false) }
        let frames = scene == .saved
            ? [CGRect(x: 30, y: 30, width: 580, height: 510), CGRect(x: 630, y: 30, width: 340, height: 510)]
            : GridGeometry.tiles(count, display: Self.display)
        return (frames, labels, true)
    }

    private func learnedSample(_ split: LearnedSplit) -> some View {
        let display = displays.first { $0.id.storageKey == split.key.display }
        let screen = display?.visibleFrame ?? Self.screen
        let usable = display.map { GridGeometry.usableFrame(screen, profile: $0.profile) } ?? screen
        let windows = split.slots.map { $0.rect.absolute(in: usable) }
        return SettingsEffectCard {
            VStack(alignment: .leading, spacing: 4) {
                SplitPreviewDiagram(screen: screen, windows: windows, labels: []).frame(height: expanded ? 180 : 95)
                Text("Most recent saved layout · \(display.map(SettingsEffect.displayName) ?? "Disconnected display")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    func comparison(_ beforeTitle: String, _ before: [CGRect], _ beforeLabels: [String],
                    _ afterTitle: String, _ after: [CGRect], _ afterLabels: [String],
                    emptySpace: CGRect? = nil, covered: CGRect? = nil) -> some View {
        SettingsEffectCard {
            HStack(alignment: .top, spacing: 6) {
                sample(beforeTitle, windows: before, labels: beforeLabels, covered: covered)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    .frame(height: diagramHeight).accessibilityHidden(true)
                sample(afterTitle, windows: after, labels: afterLabels, emptySpace: emptySpace)
            }
        }
    }

    private func sample(_ title: String, windows: [CGRect], labels: [String], emptySpace: CGRect? = nil,
                        covered: CGRect? = nil) -> some View {
        VStack(spacing: 4) {
            SplitPreviewDiagram(screen: Self.screen, windows: windows, labels: labels, emptySpace: emptySpace, coveredWindow: covered)
                .frame(height: diagramHeight)
            Text(title).font(.caption).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }
}
