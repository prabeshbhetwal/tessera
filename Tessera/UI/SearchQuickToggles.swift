import TesseraCore

/// On/off settings a search result can flip in place, keyed by catalog entry id, each with the condition its pane
/// puts on changing it. Only switches the pane binds straight to the setting: ones with side effects (Launch at
/// login, a custom theme's preview options) open their pane instead.
@MainActor
enum SearchQuickToggles {
    struct Switch {
        let path: WritableKeyPath<TesseraSettings, Bool>
        /// Whether the pane would let it change now; when not, the result's switch is dimmed.
        var enabled: @MainActor (TesseraSettings) -> Bool = { _ in true }

        @MainActor func set(_ value: Bool, on model: SettingsModel) {
            if path == \.ring.pointing { model.pointing = value }
            else { model.settings[keyPath: path] = value }
        }
    }

    static func `switch`(for entry: SettingsEntry) -> Switch? {
        if entry.id == "updates/Include beta versions", UpdatesPane.alwaysBeta { return nil }
        return all[entry.id]
    }

    private static let menuBar: @MainActor (TesseraSettings) -> Bool = { $0.showMenuBarIcon }
    private static let learning: @MainActor (TesseraSettings) -> Bool = { $0.learnSplits }
    private static let ringShown: @MainActor (TesseraSettings) -> Bool = { $0.ring.showRing }
    private static let dragSnapping: @MainActor (TesseraSettings) -> Bool = { $0.dragSnap.enabled }
    private static let pointing: @MainActor (TesseraSettings) -> Bool = { $0.ring.pointing }

    private static let all: [String: Switch] = {
        let all: [String: Switch] = [
            "general/Keep Settings on top": Switch(path: \.keepsSettingsOnTop),
            "general/Apple Intelligence search": Switch(path: \.searchUsesAppleIntelligence, enabled: { _ in AssistantAvailability.shared.isAvailable }),
            "general/Show the menu bar icon": Switch(path: \.showMenuBarIcon),
            "general/Show each item's shortcut": Switch(path: \.menuBarItems.shortcutKeys, enabled: menuBar),
            "general/Status line": Switch(path: \.menuBarItems.statusLine, enabled: menuBar),
            "general/What Just Happened?": Switch(path: \.menuBarItems.explain, enabled: menuBar),
            "general/Tile All Windows": Switch(path: \.menuBarItems.tileAll, enabled: menuBar),
            "general/Layouts submenu": Switch(path: \.menuBarItems.layoutsSubmenu, enabled: menuBar),
            "general/Restore My Desk": Switch(path: \.menuBarItems.restoreDesk, enabled: menuBar),
            "general/Snap Front Window submenu": Switch(path: \.menuBarItems.snapSubmenu, enabled: menuBar),
            "general/Columns submenu": Switch(path: \.menuBarItems.columnsSubmenu, enabled: menuBar),
            "general/Don’t Tile the front app": Switch(path: \.menuBarItems.dontTile, enabled: menuBar),
            "general/Pause Automatic Tiling": Switch(path: \.menuBarItems.pauseTiling, enabled: menuBar),
            "general/Shortcuts…": Switch(path: \.menuBarItems.shortcuts, enabled: menuBar),
            "general/Undo Last Move": Switch(path: \.menuBarItems.undo, enabled: menuBar),
            "general/Redo Last Move": Switch(path: \.menuBarItems.redo, enabled: menuBar),
            "general/Check for Updates…": Switch(path: \.menuBarItems.checkForUpdates, enabled: menuBar),
            "motion/Show messages": Switch(path: \.showHUD),
            "motion/Show tips on their own": Switch(path: \.help.autoShow),
            "motion/Dim the screen behind tips": Switch(path: \.help.dimScreen),
            "shortcuts/Enable global shortcuts": Switch(path: \.hotkeysEnabled),
            "ring/Navigate the open ring with the keyboard": Switch(path: \.ringKeyNavigation),
            "motion/Announce the selection with VoiceOver": Switch(path: \.announceSelection),
            "splits/Restore last order": Switch(path: \.splitRestoresOrder),
            "splits/Include covered windows when tiling": Switch(path: \.tileIncludesCoveredWindows),
            "splits/Learn from my adjustments": Switch(path: \.learnSplits),
            "splits/Resize neighbours to fill the display": Switch(path: \.splitReflowsNeighbours, enabled: learning),
            "splits/Rebalance neighbours after snapping": Switch(path: \.splitRebalancesOnSnap, enabled: learning),
            "splits/Learn splits from Ring and shortcut snaps": Switch(path: \.splitLearnsFromSnaps, enabled: {
                $0.learnSplits && $0.splitRebalancesOnSnap
            }),
            "splits/Fill the space when a window closes": Switch(path: \.splitFillsClosedGap, enabled: learning),
            "splits/Make room when a window opens": Switch(path: \.splitTilesNewWindow, enabled: learning),
            "splits/Remember where windows settle": Switch(path: \.remembersDesk),
            "splits/Drag a tiled window onto another to swap them": Switch(path: \.dragSwapsWindows),
            "splits/Snap back immediately when a layout won’t fit": Switch(path: \.splitInstantRollback),
            "ring/Directions: flick towards a layout": Switch(path: \.ring.directions),
            "ring/Pointing: slow down to pick a column": Switch(path: \.ring.pointing),
            "ring/Click while pointing to span several columns": Switch(path: \.ring.clickToSpan, enabled: pointing),
            "ring/Scroll while holding to change the column count": Switch(path: \.ring.scrollChangesColumns),
            "ring/Press and release without moving to tile all windows": Switch(path: \.ring.tapTilesWindows),
            "ring/Snap windows dragged to a screen edge": Switch(path: \.dragSnap.enabled),
            "ring/Left and right edges": Switch(path: \.dragSnap.sides, enabled: dragSnapping),
            "ring/Corners": Switch(path: \.dragSnap.corners, enabled: dragSnapping),
            "ring/Top edge": Switch(path: \.dragSnap.top, enabled: dragSnapping),
            "overlay/Show the ring": Switch(path: \.ring.showRing),
            "overlay/Action name and input hints": Switch(path: \.ring.showActionLabels, enabled: ringShown),
            "overlay/Dashed circle where pointing begins": Switch(path: \.ring.showBoundary, enabled: {
                $0.ring.showRing && $0.ring.directions && $0.ring.pointing
            }),
            "overlay/Frosted background": Switch(path: \.ring.frosted, enabled: ringShown),
            "overlay/Grid lines while picking a column": Switch(path: \.ring.showGrid),
            "overlay/Number the grid's columns": Switch(path: \.ring.showColumnNumbers, enabled: { $0.ring.showGrid }),
            "overlay/Pointing hint": Switch(path: \.ring.showPointingHint, enabled: { $0.ring.pointing && $0.ring.clickToSpan }),
            "motion/Animate Ring selection": Switch(path: \.ring.selectionMotionEnabled),
            "motion/Animate the preview between selections": Switch(path: \.preview.morph),
            "updates/Check for updates automatically": Switch(path: \.updates.checkAutomatically),
            "updates/Download and install automatically": Switch(path: \.updates.installAutomatically, enabled: {
                $0.updates.checkAutomatically
            }),
            "updates/Include beta versions": Switch(path: \.updates.includeBetas),
        ]
        // A renamed catalog entry would silently lose its switch.
        assert(Set(all.keys).isSubset(of: SettingsCatalog.entries.map(\.id)), "quick toggle id not in SettingsCatalog")
        return all
    }()
}
