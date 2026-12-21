import AppKit
import Carbon.HIToolbox
import Combine
import TesseraCore

/// The menu bar item, in AppKit.
///
/// SwiftUI's `MenuBarExtra` rebuilt its menu from observed state and dropped every item that read that
/// state once it changed after launch, leaving only Quit; its `isInserted` binding also once looped and
/// froze the app. An `NSStatusItem` whose menu is refreshed each time it opens has neither problem.
///
/// The icon and the optional items come from settings (General › Menu bar); About Tessera, Settings… and Quit always show.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    /// Drives the icon and which items are enabled. Set by the app delegate.
    var accessibilityGranted = Permissions.isAccessibilityTrusted {
        didSet { if accessibilityGranted != oldValue { updateIcon() } }
    }
    /// Accessibility reads as granted but the event tap can't be created (a stale entry). Set by the app delegate.
    var tapFailed = false {
        didSet { if tapFailed != oldValue { updateIcon() } }
    }

    /// Mirrors `UpdateService.updateWaiting`, so the badge appears without the menu being opened.
    private var updateWaiting = false {
        didSet { if updateWaiting != oldValue { updateIcon() } }
    }
    private var waitingSubscription: AnyCancellable?

    /// Mirrors Settings › Shortcuts › master switch, so the icon carries a pause badge while hotkeys are paused.
    private var hotkeysOn = true {
        didSet { if hotkeysOn != oldValue { updateIcon() } }
    }

    private let model: SettingsModel
    private let presenter: () -> WindowPresenter?
    private let run: (Command) -> Void
    /// The display the Columns items act on: the front window's, looked up each time the menu opens.
    private let menuFrontContext: () async -> MenuFrontContext?
    private var frontLookup: Task<MenuFrontContext?, Never>?
    private let autoTileAction: () async -> LastAutoTileAction?
    private let soloMenu: (MenuFrontContext) async -> SoloMenuSnapshot?
    private var soloLookup: Task<Void, Never>?
    private let soloItem = NSMenuItem(title: "Last Window", action: nil, keyEquivalent: "")
    private let canUndo: () async -> Bool
    private var columnsLookup: Task<Void, Never>?
    private var autoTileLookup: Task<Void, Never>?
    private var undoLookup: Task<Void, Never>?
    private let columnsSubmenu: NSMenu = {
        let menu = NSMenu()
        menu.autoenablesItems = false
        return menu
    }()
    private var updates: UpdateService?
    private let item: NSStatusItem = {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.isVisible = false
        return item
    }()
    private var icon: MenuBarIcon = .tiles
    private let aboutItem = NSMenuItem(title: "About Tessera", action: #selector(openAbout), keyEquivalent: "")
    private let status = NSMenuItem()
    private let hotkeysOffItem = NSMenuItem(title: "Resume Shortcuts", action: #selector(resumeShortcuts), keyEquivalent: "")
    private let explainItem = NSMenuItem(title: "What Just Happened?", action: #selector(explain), keyEquivalent: "")
    private let statusSeparator = NSMenuItem.separator()
    private let snapItem = NSMenuItem(title: "Snap Front Window", action: nil, keyEquivalent: "")
    private let columnsItem = NSMenuItem(title: "Columns", action: nil, keyEquivalent: "")
    private let actionsSeparator = NSMenuItem.separator()
    private let setupItem = NSMenuItem(title: "Finish Setup…", action: #selector(openSetup), keyEquivalent: "")
    private let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
    private let shortcutsItem = NSMenuItem(title: "Shortcuts…", action: #selector(openShortcuts), keyEquivalent: "")
    private let undoItem = NSMenuItem(title: "Undo Last Move", action: #selector(undoLastMove), keyEquivalent: "")
    private let undoSkipAutoTileItem = NSMenuItem(title: "", action: #selector(runCommand(_:)), keyEquivalent: "")
    private let checkItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")

    init(model: SettingsModel, updates: UpdateService? = nil,
         accessibilityGranted: Bool = Permissions.isAccessibilityTrusted,
         tapFailed: Bool = false,
         presenter: @escaping () -> WindowPresenter?,
         run: @escaping (Command) -> Void, menuFrontContext: @escaping () async -> MenuFrontContext?,
         autoTileAction: @escaping () async -> LastAutoTileAction? = { nil },
         soloMenu: @escaping (MenuFrontContext) async -> SoloMenuSnapshot? = { _ in nil },
         canUndo: @escaping () async -> Bool = { true }) {
        self.model = model
        self.accessibilityGranted = accessibilityGranted
        self.tapFailed = tapFailed
        self.hotkeysOn = model.settings.hotkeysEnabled
        self.icon = model.settings.menuBarIcon
        self.presenter = presenter
        self.run = run
        self.menuFrontContext = menuFrontContext
        self.autoTileAction = autoTileAction
        self.soloMenu = soloMenu
        self.canUndo = canUndo
        super.init()
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        status.isEnabled = false
        undoSkipAutoTileItem.isHidden = true
        for entry in [aboutItem, hotkeysOffItem, explainItem, setupItem, settingsItem, shortcutsItem, undoItem, undoSkipAutoTileItem, checkItem] { entry.target = self }
        snapItem.submenu = Self.submenu(
            [("Tile All Windows", .tileWindows(display: .current)), ("Remember Split", .rememberSplit(display: .current)),
             ("Tile Evenly", .tileEvenly(display: .current))]
                + WindowAction.allCases.map { action in (action.displayName, .apply(.action(action), display: .current)) },
            target: self, separatorsAfter: [2, 4, 8])
        soloItem.isHidden = true
        columnsItem.submenu = columnsSubmenu
        showColumns(for: nil)
        let quit = NSMenuItem(title: "Quit Tessera", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for entry in [aboutItem, .separator(), status, hotkeysOffItem, explainItem, statusSeparator, snapItem, soloItem, columnsItem,
                      actionsSeparator, setupItem, settingsItem, shortcutsItem, undoItem, undoSkipAutoTileItem, checkItem, .separator(), quit] {
            menu.addItem(entry)
        }
        item.menu = menu
        item.autosaveName = "TesseraStatusItem"
        updateIcon()
        item.isVisible = model.settings.showMenuBarIcon
        if let updates { attachUpdates(updates) }
    }

    /// Attaches `UpdateService` once post-start deferred initialisation creates it.
    func attachUpdates(_ updates: UpdateService) {
        guard self.updates !== updates else { return }
        self.updates = updates
        // `@Published` emits before the property changes, so take the emitted value rather than reading it back.
        waitingSubscription = updates.$updateWaiting.sink { [weak self] in self?.updateWaiting = $0 }
    }

    /// One-way from settings: AppKit's own hiding (crowded or notched menu bars) is never written back.
    func apply(_ settings: TesseraSettings) {
        if item.isVisible != settings.showMenuBarIcon { item.isVisible = settings.showMenuBarIcon }
        hotkeysOn = settings.hotkeysEnabled
        if icon != settings.menuBarIcon {
            icon = settings.menuBarIcon
            updateIcon()
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let granted = accessibilityGranted && !tapFailed
        let secureInput = granted && IsSecureEventInputEnabled()
        let s = model.settings
        let items = s.menuBarItems
        status.title = if !granted {
            tapFailed ? "Tessera can’t read the trigger" : "Accessibility not granted"
        } else if secureInput {
            "Paused while entering a password"
        } else {
            "Hold \(ModifierKey.describe(s.trigger.keyCodes)) to snap"
        }
        // The status line always shows when setup is unfinished or Secure Input is active: it says why keys don't fire.
        status.isHidden = granted && !secureInput && !items.statusLine
        hotkeysOffItem.isHidden = s.hotkeysEnabled
        explainItem.isHidden = !items.explain
        statusSeparator.isHidden = status.isHidden && hotkeysOffItem.isHidden && explainItem.isHidden
        snapItem.isHidden = !items.snapSubmenu
        columnsItem.isHidden = !items.columnsSubmenu
        actionsSeparator.isHidden = snapItem.isHidden && columnsItem.isHidden
        setupItem.isHidden = granted && !tapFailed
        shortcutsItem.isHidden = !items.shortcuts
        frontLookup?.cancel()
        let showsSolo = granted && !secureInput && (items.snapSubmenu || items.undo)
        let lookup: Task<MenuFrontContext?, Never>? = if showsSolo || (granted && items.columnsSubmenu) {
            Task { [menuFrontContext] in await menuFrontContext() }
        } else { nil }
        frontLookup = lookup
        updateSoloMenu(lookup: showsSolo ? lookup : nil, items: items)
        undoItem.isHidden = !items.undo
        undoSkipAutoTileItem.isHidden = true
        undoSkipAutoTileItem.representedObject = nil
        autoTileLookup?.cancel()
        undoLookup?.cancel()
        if granted, items.undo {
            undoLookup = Task { [weak self] in
                guard let hasUndo = await self?.canUndo(), !Task.isCancelled else { return }
                self?.undoItem.isEnabled = hasUndo
            }
            autoTileLookup = Task { [weak self] in
                guard let action = await self?.autoTileAction(), !Task.isCancelled else { return }
                self?.undoSkipAutoTileItem.title = "Undo and Don’t Auto-Tile \(action.appName)"
                self?.undoSkipAutoTileItem.representedObject = CommandBox(
                    .undoAndSkipAutoTile(bundleID: action.bundleID, appName: action.appName, expectedMarker: action.undoMarker))
                self?.undoSkipAutoTileItem.isEnabled = true
                self?.undoSkipAutoTileItem.isHidden = false
            }
        }
        for entry in [explainItem, snapItem, columnsItem] { entry.isEnabled = granted }
        undoItem.isEnabled = granted
        // A waiting update shows its item even when hidden in settings, so the cue can reach the person;
        // clicking it brings Sparkle's alert forward.
        checkItem.title = updateWaiting ? "Update Available…" : "Check for Updates…"
        checkItem.isHidden = !items.checkForUpdates && !updateWaiting
        // Not gated on Accessibility: updating is how a broken build gets fixed. Greyed only while a check runs.
        checkItem.isEnabled = updates?.canCheckForUpdates ?? false
        // Read each time the menu opens, so a hotkey changed in Settings › Shortcuts shows straight away.
        // Global hotkeys off: the menu doesn't show them either, or they'd seem to work only while the menu is open.
        let keys = s.showsMenuShortcuts
        explainItem.showShortcut(for: .explain, in: s.hotkeys, visible: keys)
        undoItem.showShortcut(for: .undo, in: s.hotkeys, visible: keys)
        settingsItem.showShortcut(for: .openSettings, in: s.hotkeys, visible: keys, fallback: (",", .command))
        showShortcuts(in: snapItem.submenu)
        // The front window's display is an Accessibility query (up to 0.3 s on a slow app). Until it answers,
        // the last display's counts must not stay clickable: they would run against whichever display is current now.
        columnsLookup?.cancel()
        guard granted, items.columnsSubmenu else { return }
        showColumnsNote("Finding Front Window…")
        columnsLookup = Task { [weak self] in
            let front = await lookup?.value
            guard !Task.isCancelled else { return }
            self?.showColumns(for: front?.display)
        }
    }

    private func updateSoloMenu(lookup: Task<MenuFrontContext?, Never>?, items: MenuBarItems) {
        soloLookup?.cancel()
        soloItem.isHidden = true
        undoItem.title = "Undo Last Move"
        undoItem.representedObject = nil
        guard let lookup else { return }
        soloLookup = Task { [weak self] in
            guard let self, let front = await lookup.value, !Task.isCancelled,
                  let snapshot = await soloMenu(front), !Task.isCancelled else { return }
            if items.undo, snapshot.marker != nil {
                undoItem.title = snapshot.undoTitle
                undoItem.representedObject = CommandBox(.soloWindow(.undo, token: snapshot.token))
            }
            if items.snapSubmenu {
                soloItem.title = "Last Window · " + snapshot.appName
                soloItem.submenu = Self.submenu(snapshot.entries, target: self, separatorsAfter: [0])
                soloItem.isHidden = false
            }
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        frontLookup?.cancel()
        frontLookup = nil
        soloLookup?.cancel()
        soloLookup = nil
        columnsLookup?.cancel()
        columnsLookup = nil
        autoTileLookup?.cancel()
        autoTileLookup = nil
        undoLookup?.cancel()
        undoLookup = nil
    }

    /// Only the counts `display` allows, its current count ticked. Updates `columnsSubmenu` in place so an open
    /// submenu never flickers or dismisses when the async front-window query answers.
    private func showColumns(for display: DisplayContext?) {
        guard let display else {
            columnsItem.title = "Columns"
            return showColumnsNote("No Window in Front")
        }
        let portrait = display.range.isPortrait
        columnsItem.title = portrait ? "Rows" : "Columns"
        let entries = ColumnsMenu.entries(range: display.range.minCols...display.range.maxCols,
                                          current: display.profile.columns, portrait: portrait)
        columnsSubmenu.removeAllItems()
        for (index, entry) in entries.enumerated() {
            let item = NSMenuItem(title: entry.title, action: #selector(runCommand(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = CommandBox(.columns(entry.change, display: .current))
            item.isEnabled = entry.enabled
            item.state = entry.checked ? .on : .off
            columnsSubmenu.addItem(item)
            if index == 1 { columnsSubmenu.addItem(.separator()) }
        }
        showShortcuts(in: columnsSubmenu)
    }

    /// Updates `columnsSubmenu` in place to hold one greyed note, so nothing in it can be chosen.
    private func showColumnsNote(_ title: String) {
        columnsSubmenu.removeAllItems()
        let note = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        note.isEnabled = false
        columnsSubmenu.addItem(note)
    }

    private func showShortcuts(in menu: NSMenu?) {
        let s = model.settings
        for entry in menu?.items ?? [] {
            entry.showShortcut(for: (entry.representedObject as? CommandBox)?.command, in: s.hotkeys,
                               visible: s.showsMenuShortcuts)
        }
    }

    private func updateIcon() {
        let healthy = accessibilityGranted && !tapFailed
        item.button?.image = healthy
            // Paused hotkeys badge the chosen picture rather than replace it, so the picker always shows its effect;
            // the trigger itself still works.
            ? icon.image(paused: !hotkeysOn, updateWaiting: updateWaiting)
            : NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Tessera needs permission")?
                .withSymbolConfiguration(.init(paletteColors: [.systemOrange]))
    }

    /// A submenu whose items run commands. Each item carries its command; `separatorsAfter` splits the list into groups.
    private static func submenu(_ entries: [(String, Command)], target: StatusItemController, separatorsAfter: Set<Int> = []) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false   // else AppKit re-enables the Columns steps greyed at the ends of the range
        for (index, entry) in entries.enumerated() {
            let item = NSMenuItem(title: entry.0, action: #selector(runCommand(_:)), keyEquivalent: "")
            item.target = target
            item.representedObject = CommandBox(entry.1)
            menu.addItem(item)
            if separatorsAfter.contains(index) { menu.addItem(.separator()) }
        }
        return menu
    }

    @objc private func runCommand(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? CommandBox else { return }
        run(box.command)
    }

    @objc private func openSetup() { presenter()?.showOnboarding(startStep: OnboardingView.accessibilityStep) }
    @objc private func openSettings() { presenter()?.showSettings() }
    @objc private func openShortcuts() { presenter()?.showSettings(pane: .shortcuts) }
    @objc private func resumeShortcuts() { model.settings.hotkeysEnabled = true }
    @objc private func openAbout() { presenter()?.showSettings(pane: .about) }
    @objc private func explain() { run(.explain) }
    @objc private func undoLastMove() {
        run((undoItem.representedObject as? CommandBox)?.command ?? .undo)
    }
    @objc private func checkForUpdates() { updates?.checkForUpdates() }
}

/// `Command` is a Swift enum; menu items carry objects.
private final class CommandBox: NSObject {
    let command: Command
    init(_ command: Command) { self.command = command }
}
