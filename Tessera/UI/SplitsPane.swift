import SwiftUI
import TesseraCore

/// Learned splits (window arrangements remembered per display): how they are learned, and a list to forget.
struct SplitsPane: View {
    private static let waitInfo = "Tessera waits to see if a new app’s window stays open before using the default layout. "
        + "Choose 0 for no extra wait. A saved split skips this delay."
    @Bindable var model: SettingsModel
    let displays: [DisplayContext]
    @Environment(\.settingsHighlight) private var highlight
    @State private var confirmingForgetAll = false
    /// Key of the display whose splits sheet is open.
    @State private var managing: String?
    @State private var snapOptionsExpanded = false
    @State private var closeOptionsExpanded = false
    @State private var openOptionsExpanded = false

    private static let snapAnchors: Set<String> = [
        "Rebalance on", "Learn splits from Ring and shortcut snaps",
    ]
    private static let closeAnchors: Set<String> = [
        "When a window is minimised", "When a window closes but its app keeps running", "When a corner window closes",
    ]
    private static let openAnchors: Set<String> = [
        "Make room on", "Wait before tiling a new app",
        "When a new window won’t fit in a row",
    ]

    var body: some View {
        Form {
            Section {
                Toggle("Learn from my adjustments", isOn: $model.settings.learnSplits).settingAnchor("Learn from my adjustments")
                Toggle("Resize neighbours to fill the display", isOn: $model.settings.splitReflowsNeighbours).settingAnchor("Resize neighbours to fill the display")
                    .disabled(!model.settings.learnSplits)
                Toggle("Rebalance neighbours after snapping", isOn: $model.settings.splitRebalancesOnSnap)
                    .disabled(!model.settings.learnSplits)
                    .settingAnchor("Rebalance neighbours after snapping")
                DisclosureGroup("Snap rebalancing options", isExpanded: $snapOptionsExpanded) {
                    Picker("Rebalance on", selection: $model.settings.splitSnapRebalanceScope) {
                        Text("Tiled displays only").tag(SplitSnapRebalanceScope.tiledDisplays)
                        Text("Every display").tag(SplitSnapRebalanceScope.everyDisplay)
                    }
                    .disabled(!model.settings.learnSplits || !model.settings.splitRebalancesOnSnap)
                    .settingAnchor("Rebalance on")
                    Toggle("Learn splits from Ring and shortcut snaps", isOn: $model.settings.splitLearnsFromSnaps)
                        .disabled(!model.settings.learnSplits || !model.settings.splitRebalancesOnSnap)
                        .settingAnchor("Learn splits from Ring and shortcut snaps")
                }
                Toggle("Include covered windows when tiling", isOn: $model.settings.tileIncludesCoveredWindows)
                    .settingAnchor("Include covered windows when tiling")
            } header: {
                InfoHeader("Automatic tiling", info: "Tessera learns how you adjust tiled windows, keeps neighbours aligned, and lets Tile All Windows and Tile Evenly include windows covered by others on the same display and Space.")
            }

            Section {
                Toggle("Drag a tiled window onto another to swap them", isOn: $model.settings.dragSwapsWindows)
                    .settingAnchor("Drag a tiled window onto another to swap them")
            } header: {
                InfoHeader("Swapping windows", info: "Drag a tiled window by its title bar and drop it on another in its group. They trade places. Drop it anywhere else, or press Esc first, and nothing else moves.")
            }

            Section {
                Toggle("Fill the space when a window closes", isOn: $model.settings.splitFillsClosedGap).settingAnchor("Fill the space when a window closes")
                    .disabled(!model.settings.learnSplits)
                DisclosureGroup("Closing and minimise rules", isExpanded: $closeOptionsExpanded) {
                    SplitRulePicker("When a window is minimised", selection: $model.settings.splitOnMinimise) {
                        Text("Re-tile remaining windows").tag(SplitMinimiseAction.retile)
                        Text("Leave the space empty").tag(SplitMinimiseAction.leaveSpace)
                    }
                    .disabled(!model.settings.learnSplits || !model.settings.splitFillsClosedGap)
                    .settingAnchor("When a window is minimised")
                    SplitRulePicker("When a window closes but its app keeps running", selection: $model.settings.splitOnCloseKeepsRunning) {
                        Text("Re-tile remaining windows").tag(SplitMinimiseAction.retile)
                        Text("Leave the space empty").tag(SplitMinimiseAction.leaveSpace)
                    }
                    .disabled(!model.settings.learnSplits || !model.settings.splitFillsClosedGap)
                    .settingAnchor("When a window closes but its app keeps running")
                    SplitRulePicker("When a corner window closes", selection: $model.settings.splitCornerCloseAction) {
                        Text("Expand the stacked window").tag(SplitCornerCloseAction.expandPartner)
                        Text("Restore the saved split").tag(SplitCornerCloseAction.restoreSplit)
                    }
                    .disabled(!model.settings.learnSplits || !model.settings.splitFillsClosedGap)
                    .settingAnchor("When a corner window closes")
                }

                Toggle("Make room when a window opens", isOn: $model.settings.splitTilesNewWindow)
                    .disabled(!model.settings.learnSplits)
                    .settingAnchor("Make room when a window opens")
                DisclosureGroup("New window and overflow rules", isExpanded: $openOptionsExpanded) {
                    SplitRulePicker("Make room on", selection: $model.settings.splitNewWindowScope) {
                        Text("Displays already tiled").tag(SplitNewWindowScope.tiledDisplays)
                        Text("Also wherever the apps have a split").tag(SplitNewWindowScope.rememberedSplits)
                        Text("Every display").tag(SplitNewWindowScope.everyDisplay)
                    }
                    .help("Without a saved split, a layout starts only when you open an app beside one window each of other apps, and only if the display has room for all of them.")
                    .disabled(!model.settings.learnSplits || !model.settings.splitTilesNewWindow)
                    .settingAnchor("Make room on")
                    LabeledContent {
                        HStack(spacing: 6) {
                            let wait = Binding<Int>(
                                get: { model.settings.splitNewWindowWaitSeconds },
                                set: { model.settings.splitNewWindowWait = min(max($0, 0), TesseraSettings.maxNewWindowWait) }
                            )
                            TextField("Seconds", value: wait, format: .number)
                                .labelsHidden().multilineTextAlignment(.trailing).frame(width: 44)
                            Stepper("Seconds", value: wait,
                                    in: 0...TesseraSettings.maxNewWindowWait).labelsHidden()
                            Text("s")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("Wait before tiling a new app")
                            InfoButton(topic: "Wait before tiling a new app", text: Self.waitInfo)
                        }
                    }
                    .disabled(!model.settings.learnSplits || !model.settings.splitTilesNewWindow)
                    .settingAnchor("Wait before tiling a new app")
                    SplitRulePicker("When a new window won’t fit in a row", selection: $model.settings.splitJoinOverflowAction) {
                        Text("Keep the group intact").tag(SplitJoinOverflowAction.keepIntact)
                        Text("Arrange in a grid").tag(SplitJoinOverflowAction.arrangeInGrid)
                    }
                    .help("Applies when a newly opened window’s minimum size prevents another column from fitting in a single row.")
                    .disabled(!model.settings.learnSplits || !model.settings.splitTilesNewWindow)
                    .settingAnchor("When a new window won’t fit in a row")
                }
            } header: {
                Text("Closing and opening windows")
            } footer: {
                VStack(spacing: 6) {
                    if model.settings.learnSplits && !model.settings.splitFillsClosedGap {
                        Footer("Closing and minimise rules need “Fill the space when a window closes”.")
                    }
                    PausedTilingNote(model: model)
                }
            }

            Section {
                Toggle("Snap back immediately when a layout won’t fit", isOn: $model.settings.splitInstantRollback)
                    .settingAnchor("Snap back immediately when a layout won’t fit")
            } header: {
                InfoHeader("Layout recovery", info: "Applies when manual tiling, rebalancing or opening a window produces a layout that cannot fit.")
            }

            Section {
                Toggle("Restore last order", isOn: $model.settings.splitRestoresOrder).settingAnchor("Restore last order")
                Picker("Empty space when order changes", selection: $model.settings.splitGapPlacement) {
                    Text("Stays in place").tag(SplitGapPlacement.staysInPlace)
                    Text("Follows its neighbour").tag(SplitGapPlacement.followsNeighbour)
                }
                .disabled(model.settings.splitRestoresOrder)
                .settingAnchor("Empty space when order changes")
            } header: {
                Text("Restoring a split")
            } footer: {
                if model.settings.splitRestoresOrder {
                    Footer("While Restore last order is on, windows and gaps return to their saved slots.")
                } else {
                    Footer("Applies when the order changes within a saved row, or a stacked column on a portrait display.")
                }
            }

            // One short row per display, so the pane stays short with any number of displays; each display's
            // splits are listed, searched and forgotten in its own sheet.
            let groups = displayGroups
            Section {
                ForEach(groups) { group in
                    DisplaySplitsRow(group: group) { managing = group.id }
                }
                if !groups.isEmpty || highlight == "splits/Forget All…" {
                    HStack {
                        Spacer()
                        Button("Forget All…", role: .destructive) { confirmingForgetAll = true }
                            .disabled(groups.isEmpty)
                            .settingAnchor("Forget All…")
                    }
                }
            } header: {
                InfoHeader("Learned splits", info: "Window layouts Tessera remembers, for each display. "
                    + "Forget one and Tessera chooses a layout for those apps the next time it tiles them.")
                    .settingAnchor("Learned splits")
            } footer: {
                if groups.isEmpty {
                    Footer("Nothing learned yet. Adjust tiled windows by hand, or choose Remember Split in the menu bar.")
                }
            }

            NamedLayoutsSection(model: model, displays: displays)
            RestoreDeskSection(model: model, displays: displays)

            ResetSection(keeps: "Keeps your learned splits, named layouts and remembered desks.", changes: "You’ll lose every choice on this pane about learning, rebalancing, swapping, closed or minimised windows, new windows and restoring a split. Tessera remembers where windows settle again.") {
                let defaults = TesseraSettings.defaults
                var settings = model.settings
                settings.tileIncludesCoveredWindows = defaults.tileIncludesCoveredWindows
                settings.learnSplits = defaults.learnSplits
                settings.dragSwapsWindows = defaults.dragSwapsWindows
                settings.splitReflowsNeighbours = defaults.splitReflowsNeighbours
                settings.splitRebalancesOnSnap = defaults.splitRebalancesOnSnap
                settings.splitSnapRebalanceScope = defaults.splitSnapRebalanceScope
                settings.splitLearnsFromSnaps = defaults.splitLearnsFromSnaps
                settings.splitFillsClosedGap = defaults.splitFillsClosedGap
                settings.splitCornerCloseAction = defaults.splitCornerCloseAction
                settings.splitOnMinimise = defaults.splitOnMinimise
                settings.splitOnCloseKeepsRunning = defaults.splitOnCloseKeepsRunning
                settings.splitTilesNewWindow = defaults.splitTilesNewWindow
                settings.splitNewWindowScope = defaults.splitNewWindowScope
                settings.splitNewWindowWait = defaults.splitNewWindowWait
                settings.splitJoinOverflowAction = defaults.splitJoinOverflowAction
                settings.splitInstantRollback = defaults.splitInstantRollback
                settings.splitRestoresOrder = defaults.splitRestoresOrder
                settings.splitGapPlacement = defaults.splitGapPlacement
                settings.splitGapWhenGrowing = defaults.splitGapWhenGrowing
                settings.remembersDesk = defaults.remembersDesk
                model.settings = settings
            }
        }
        .formStyle(.grouped)
        .onChange(of: highlight, initial: true) { _, id in
            guard let id else { return }
            if Self.snapAnchors.contains(where: { id == "splits/\($0)" }) { snapOptionsExpanded = true }
            if Self.closeAnchors.contains(where: { id == "splits/\($0)" }) { closeOptionsExpanded = true }
            if Self.openAnchors.contains(where: { id == "splits/\($0)" }) { openOptionsExpanded = true }
        }
        .sheet(isPresented: Binding(get: { managing != nil }, set: { if !$0 { managing = nil } })) {
            let group = displayGroups.first { $0.id == managing }
            LearnedSplitsSheet(title: group?.title ?? "", splits: group?.splits ?? []) { keys in
                var next = model.settings
                next.forgetSplits(keys)
                model.settings = next
            }
        }
        .confirmationDialog(
            "Forget all learned splits? Tile All Windows will choose layouts again.",
            isPresented: $confirmingForgetAll, titleVisibility: .visible
        ) {
            Button("Forget All", role: .destructive) {
                var next = model.settings
                next.forgetSplits(next.learnedSplits.map(\.key))
                model.settings = next
            }
        }
    }

    /// One display's splits, newest first, titled with the display's name.
    struct DisplayGroup: Identifiable {
        let id: String
        let title: String
        let connected: Bool
        let splits: [LearnedSplit]
    }

    /// Connected displays first in system order, then disconnected ones sorted by key.
    private var displayGroups: [DisplayGroup] {
        let byDisplay = Dictionary(grouping: model.settings.learnedSplits, by: \.key.display)
        var seen = Set<String>()
        let connected = displays.map(\.id.storageKey).filter { seen.insert($0).inserted }
        let order = connected.filter { byDisplay[$0] != nil }
            + byDisplay.keys.filter { !connected.contains($0) }.sorted()
        let rows: [(id: String, splits: [LearnedSplit])] = order.compactMap { id in
            guard let splits = byDisplay[id]?.sorted(by: { $0.updated > $1.updated }), !splits.isEmpty else { return nil }
            return (id, splits)
        }
        // Several disconnected displays would all be "Not connected", and two monitors can share a name; number them apart.
        let titles = SplitLabel.numbered(rows.map { SplitLabel.display($0.splits[0].key, displays: displays) })
        return zip(rows, titles).map { row, title in
            DisplayGroup(id: row.id, title: title, connected: connected.contains(row.id), splits: row.splits)
        }
    }
}

/// One display in the Learned splits list: its name, whether it's connected, how many splits, and Manage….
private struct DisplaySplitsRow: View {
    let group: SplitsPane.DisplayGroup
    let manage: () -> Void

    var body: some View {
        LabeledContent {
            HStack(spacing: 12) {
                Text(LearnedSplitsSheet.count(group.splits.count))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button("Manage\u{2026}", action: manage)
                    .accessibilityLabel("Manage splits on \(group.title)")
            }
        } label: {
            Label {
                Text(group.title)
            } icon: {
                Image(systemName: "display")
                    .foregroundStyle(group.connected ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            }
        }
    }
}

#Preview {
    SplitsPane(model: SettingsModel(), displays: [])
}

/// Long rules need their own line even when the sidebar and preview are both visible.
private struct SplitRulePicker<Value: Hashable, Options: View>: View {
    let title: String
    @Binding var selection: Value
    @ViewBuilder let options: Options

    init(_ title: String, selection: Binding<Value>, @ViewBuilder options: () -> Options) {
        self.title = title
        _selection = selection
        self.options = options()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
            Picker(title, selection: $selection) { options }
                .labelsHidden()
                .accessibilityLabel(title)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }
}
