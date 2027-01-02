import AppKit
import TesseraCore

/// The submenus, and what the menu learns once it is open. Every item here exists before the menu opens.
extension MenuBarMenu {
    static func command(_ title: String, _ command: Command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(runCommand(_:)), keyEquivalent: "")
        item.representedObject = CommandBox(command)
        return item
    }

    static func emptyMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        return menu
    }

    private static let soloItems: [(title: String, action: SoloAction)] = [
        ("Centre at One Third", .centreThird), ("Remember This Size and Position", .remember),
        ("Use This Layout for This Display", .useForDisplay), ("Keep in Place on This Display", .keep),
        ("Forget Preference", .forget),
    ]

    func makeSnapMenu() -> NSMenu {
        let menu = Self.emptyMenu()
        var entries = [Self.command("Remember Split", .rememberSplit(display: .current)),
                       Self.command("Tile Evenly", .tileEvenly(display: .current)), .separator()]
        for (index, action) in WindowAction.allCases.enumerated() {
            entries.append(Self.command(action.displayName, .apply(.action(action), display: .current)))
            if [1, 5].contains(index) { entries.append(.separator()) }
        }
        entries += [.separator(), solo, undoAndSkip]
        let last = Self.emptyMenu()
        for (index, entry) in Self.soloItems.enumerated() {
            let item = NSMenuItem(title: entry.title, action: #selector(runCommand(_:)), keyEquivalent: "")
            item.target = self
            last.addItem(item)
            if index == 0 { last.addItem(.separator()) }
        }
        solo.submenu = last
        solo.toolTip = "For a window that is alone on its display."
        undoAndSkip.toolTip = "For an app Tessera has just tiled by itself."
        for item in entries {
            if !item.isSeparatorItem { item.target = self }
            menu.addItem(item)
        }
        return menu
    }

    /// Built before the menu opens, like everything whose items come and go.
    func fillLayouts() {
        let manage = NSMenuItem(title: "Manage Layouts…", action: #selector(openLayouts), keyEquivalent: "")
        let entries = model.settings.namedLayouts.map { Self.command($0.name, .applyLayout(name: $0.name)) }
        layouts.submenu?.removeAllItems()
        for item in entries + [.separator(), manage] {
            if !item.isSeparatorItem { item.target = self }
            layouts.submenu?.addItem(item)
        }
    }

    func cancelLookups() {
        for task in lookups { task.cancel() }
        lookups = []
    }

    /// Greys whatever depends on the front window, then asks. Accessibility can take up to 0.3 s on a slow app, and until
    /// it answers, the last display's counts must not stay clickable.
    func startLookups(granted: Bool, secureInput: Bool) {
        let items = model.settings.menuBarItems
        layOutColumns()
        solo.title = "Last Window"
        solo.isEnabled = false
        undo.title = "Undo Last Move"
        undo.representedObject = nil
        undo.isEnabled = false
        redo.isEnabled = false
        undoAndSkip.title = Self.undoAndSkipTitle
        undoAndSkip.representedObject = nil
        undoAndSkip.isEnabled = false
        guard granted else { return }

        if items.undo || items.snapSubmenu {
            lookups.append(Task { [weak self, source] in
                let canUndo = await source.canUndo()
                guard !Task.isCancelled else { return }
                self?.undo.isEnabled = canUndo
            })
            lookups.append(Task { [weak self, source] in
                guard let action = await source.autoTileAction(), !Task.isCancelled, let self else { return }
                undoAndSkip.title = "Undo and Don’t Auto-Tile \(action.appName)"
                undoAndSkip.representedObject = CommandBox(
                    .undoAndSkipAutoTile(bundleID: action.bundleID, appName: action.appName, expectedMarker: action.undoMarker))
                undoAndSkip.isEnabled = true
            })
        }
        if items.redo {
            lookups.append(Task { [weak self, source] in
                let canRedo = await source.canRedo()
                guard !Task.isCancelled else { return }
                self?.redo.isEnabled = canRedo
            })
        }
        let needsSolo = !secureInput && (items.undo || items.snapSubmenu)
        guard needsSolo || items.columnsSubmenu else { return }
        lookups.append(Task { [weak self, source] in
            let front = await source.front()
            guard !Task.isCancelled else { return }
            self?.showColumns(for: front?.display)
            guard needsSolo, let front, let snapshot = await source.solo(front), !Task.isCancelled else { return }
            self?.showSolo(snapshot)
        })
    }

    private func showSolo(_ snapshot: SoloMenuSnapshot) {
        if snapshot.marker != nil {
            undo.title = snapshot.undoTitle
            undo.representedObject = CommandBox(.soloWindow(.undo, token: snapshot.token))
        }
        let entries = snapshot.entries
        let items = (solo.submenu?.items ?? []).filter { !$0.isSeparatorItem }
        for (item, fixed) in zip(items, Self.soloItems) {
            let entry = entries.first { if case .soloWindow(fixed.action, _) = $0.1 { true } else { false } }
            item.title = entry?.0 ?? fixed.title
            item.representedObject = entry.map { CommandBox($0.1) }
            item.isEnabled = entry != nil
        }
        solo.title = "Last Window · " + snapshot.appName
        solo.isEnabled = true
    }

    /// One item for every count any connected display allows, all greyed until the front window's display is known.
    /// Laid out before the menu opens; `showColumns` then only enables, ticks and renames them.
    private func layOutColumns() {
        guard let menu = columns.submenu else { return }
        let ranges = source.displays().map(\.range)
        let low = ranges.map(\.minCols).min() ?? 1, high = max(low, ranges.map(\.maxCols).max() ?? low)
        let allPortrait = !ranges.isEmpty && ranges.allSatisfy(\.isPortrait)
        menu.removeAllItems()
        for (index, entry) in ColumnsMenu.entries(range: low...high, current: 0, portrait: allPortrait).enumerated() {
            let item = Self.command(entry.title, .columns(entry.change, display: .current))
            item.target = self
            item.isEnabled = false
            showShortcut(on: item)
            menu.addItem(item)
            if index == 1 { menu.addItem(.separator()) }
        }
        columns.title = allPortrait ? "Rows" : "Columns"
        columns.toolTip = "For the display the front window is on."
    }

    private func showColumns(for display: DisplayContext?) {
        guard let display else { return }
        let portrait = display.range.isPortrait
        columns.title = portrait ? "Rows" : "Columns"
        let allowed = ColumnsMenu.entries(range: display.range.minCols...display.range.maxCols,
                                          current: display.profile.columns, portrait: portrait)
        for item in columns.submenu?.items ?? [] {
            guard case let .columns(change, _)? = (item.representedObject as? CommandBox)?.command else { continue }
            let entry = allowed.first { $0.change == change }
            // A count this display can't have stays greyed, in its own unit.
            item.title = entry?.title ?? (portrait ? item.title.replacingOccurrences(of: "Column", with: "Row") : item.title)
            item.isEnabled = entry?.enabled ?? false
            item.state = entry?.checked == true ? .on : .off
            // The display these counts belong to, whichever is in front by the time of the click.
            item.representedObject = CommandBox(.columns(change, display: .id(display.id.storageKey)))
        }
    }
}
