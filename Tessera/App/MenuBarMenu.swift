import AppKit
import Carbon.HIToolbox
import TesseraCore

/// The menu bar menu. Which items show, and their order, is settled in `menuNeedsUpdate`, before the menu opens. Answers
/// that arrive while it is open (`MenuBarMenu+Lookups`) only enable an item or change its title or tick in place, so
/// nothing ever moves under the pointer.
@MainActor
final class MenuBarMenu: NSObject, NSMenuDelegate {
    /// What the menu asks the rest of the app for.
    struct Source {
        var presenter: () -> WindowPresenter?
        var run: (Command) -> Void
        /// The front window, its display and its Space, looked up each time the menu opens.
        var front: () async -> MenuFrontContext?
        var autoTileAction: () async -> LastAutoTileAction?
        var solo: (MenuFrontContext) async -> SoloMenuSnapshot?
        var canUndo: () async -> Bool
        var canRedo: () async -> Bool
        /// The display in use and how many windows are tiled there (nil while Tessera doesn't watch for it).
        var tiled: () -> (display: String, windows: Int?)?
        var displays: () -> [DisplayContext]
        /// The app in front, as the menu opens.
        var frontApp: @MainActor () -> (bundleID: String, name: String)? = MenuBarMenu.frontmostApp
        /// Drops any automatic move already on its way for an app that was just excluded.
        var stopTiling: (_ bundleID: String) -> Void
        var isEnteringPassword: () -> Bool = { IsSecureEventInputEnabled() }
        /// The setup page the person left, until they finish setup.
        var unfinishedSetup: () -> Int? = { SetupProgress().unfinishedStep }
    }

    /// Mirrors what `StatusItemController` knows.
    var accessibilityGranted = false {
        didSet { if accessibilityGranted { accessibilityWorked = true } }
    }
    private var accessibilityWorked = false
    var tapFailed = false
    var updateWaiting = false
    var updates: UpdateService?

    let model: SettingsModel
    let source: Source
    let menu = NSMenu()
    var lookups: [Task<Void, Never>] = []

    let status = NSMenuItem()
    let resume = NSMenuItem(title: "Resume Shortcuts", action: #selector(resumeShortcuts), keyEquivalent: "")
    let setup = NSMenuItem(title: "Finish Setup…", action: #selector(openSetup), keyEquivalent: "")
    let undo = NSMenuItem(title: "Undo Last Move", action: #selector(undoLastMove), keyEquivalent: "")
    let redo = MenuBarMenu.command("Redo Last Move", .redo)
    let explain = MenuBarMenu.command("What Just Happened?", .explain)
    let tileAll = MenuBarMenu.command("Tile All Windows", .tileWindows(display: .current))
    let restoreDesk = MenuBarMenu.command("Restore My Desk", .restoreDesk)
    let layouts = NSMenuItem(title: "Layouts", action: nil, keyEquivalent: "")
    let snap = NSMenuItem(title: "Snap Front Window", action: nil, keyEquivalent: "")
    let columns = NSMenuItem(title: "Columns", action: nil, keyEquivalent: "")
    let dontTile = NSMenuItem(title: "Don’t Tile This App", action: #selector(toggleTiling(_:)), keyEquivalent: "")
    let pause = NSMenuItem(title: "Pause Automatic Tiling", action: #selector(togglePause), keyEquivalent: "")
    let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
    let shortcuts = NSMenuItem(title: "Shortcuts…", action: #selector(openShortcuts), keyEquivalent: "")
    let check = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
    /// In the Snap submenu, always listed so they never pop in; enabled once they apply.
    let solo = NSMenuItem(title: "Last Window", action: nil, keyEquivalent: "")
    let undoAndSkip = NSMenuItem(title: MenuBarMenu.undoAndSkipTitle, action: #selector(runCommand(_:)), keyEquivalent: "")
    static let undoAndSkipTitle = "Undo and Don’t Auto-Tile"

    /// Groups in order; a separator shows above a group when it and one before it have something to show.
    private var groups: [(separator: NSMenuItem?, items: [NSMenuItem])] = []

    init(model: SettingsModel, source: Source) {
        self.model = model
        self.source = source
        super.init()
        let quit = NSMenuItem(title: "Quit Tessera", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        groups = [(nil, [status, resume, setup]), (.separator(), [undo, redo, explain]), (.separator(), [tileAll, restoreDesk, layouts, snap, columns]),
                  (.separator(), [dontTile, pause]), (.separator(), [settings, shortcuts, check, quit])]
        for group in groups {
            if let separator = group.separator { menu.addItem(separator) }
            for item in group.items {
                menu.addItem(item)
                // Quit goes to the app itself.
                if item !== quit { item.target = self }
            }
        }
        menu.autoenablesItems = false
        menu.delegate = self
        status.isEnabled = false
        pause.toolTip = "Stops Tessera tiling by itself when windows open, close or are minimised. Your own snaps and tiles "
            + "still work. Lasts until you resume it or quit Tessera."
        restoreDesk.toolTip = "Puts windows back where they last settled on the displays connected now."
        layouts.submenu = Self.emptyMenu()
        snap.submenu = makeSnapMenu()
        columns.submenu = Self.emptyMenu()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        cancelLookups()
        let s = model.settings
        let items = s.menuBarItems
        let granted = accessibilityGranted && !tapFailed
        let secureInput = granted && source.isEnteringPassword()

        // The status line always shows when setup is unfinished or Secure Input is active: it says why keys don't fire.
        let line = statusLine(granted: granted, secureInput: secureInput)
        status.title = line ?? ""
        status.isHidden = line == nil || (granted && !secureInput && !items.statusLine)
        resume.isHidden = s.hotkeysEnabled
        setup.isHidden = granted && source.unfinishedSetup() == nil
        undo.isHidden = !items.undo
        redo.isHidden = !items.redo
        explain.isHidden = !items.explain
        tileAll.isHidden = !items.tileAll
        restoreDesk.isHidden = !items.restoreDesk
        layouts.isHidden = !items.layoutsSubmenu || s.namedLayouts.isEmpty
        snap.isHidden = !items.snapSubmenu
        columns.isHidden = !items.columnsSubmenu
        dontTile.isHidden = !items.dontTile
        pause.isHidden = !items.pauseTiling
        shortcuts.isHidden = !items.shortcuts
        // A waiting update shows its item even when hidden in settings, so the cue can reach the person;
        // clicking it brings Sparkle's alert forward.
        check.title = updateWaiting ? "Update Available…" : "Check for Updates…"
        check.isHidden = !items.checkForUpdates && !updateWaiting
        // Not gated on Accessibility: updating is how a broken build gets fixed. Greyed only while a check runs.
        check.isEnabled = updates?.canCheckForUpdates ?? false
        showSeparators()

        if !layouts.isHidden { fillLayouts() }
        for entry in [explain, tileAll, restoreDesk, layouts, snap, columns] { entry.isEnabled = granted }
        showFrontApp()
        showPause()
        showShortcuts()
        startLookups(granted: granted, secureInput: secureInput)
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        cancelLookups()
    }

    private func statusLine(granted: Bool, secureInput: Bool) -> String? {
        if tapFailed { return "Tessera can’t read the trigger" }
        if !granted { return "Accessibility not granted" }
        if secureInput { return "Paused while entering a password" }
        guard let tiled = source.tiled() else { return nil }
        guard let count = tiled.windows else { return tiled.display }
        return tiled.display + " · " + (count == 0 ? "no windows tiled" : count == 1 ? "1 window tiled" : "\(count) windows tiled")
    }

    private func showSeparators() {
        var shown = false
        for group in groups {
            let hasItems = group.items.contains { !$0.isHidden }
            group.separator?.isHidden = !hasItems || !shown
            shown = shown || hasItems
        }
    }

    /// "Don’t Tile Safari", for the app in front as the menu opens. It keeps that app's ID, so a click acts on it alone.
    private func showFrontApp() {
        let app = source.frontApp()
        let s = model.settings
        let ignored = app.map { s.excludedBundleIDs.contains($0.bundleID) } ?? false
        dontTile.title = app.map { "Don’t Tile \($0.name)" } ?? "Don’t Tile This App"
        dontTile.representedObject = app?.bundleID
        dontTile.state = ignored || app.map { s.autoTileExcludedBundleIDs.contains($0.bundleID) } == true ? .on : .off
        dontTile.isEnabled = app != nil && !ignored && !model.isReplacingSettings
        dontTile.toolTip = ignored ? "Tessera ignores this app completely. Change that in Settings › Excluded Apps."
            : "Tessera leaves this app’s windows out of automatic tiling. You can still snap them yourself."
    }

    private func showPause() {
        let s = model.settings
        pause.state = model.isTilingPaused ? .on : .off
        // Nothing to pause when Settings has it all off.
        pause.isEnabled = model.isTilingPaused || (s.learnSplits && (s.splitTilesNewWindow || s.splitFillsClosedGap))
    }

    /// Read each time the menu opens, so a hotkey changed in Settings › Shortcuts shows straight away.
    /// Global hotkeys off: the menu doesn't show them either, or they'd seem to work only while the menu is open.
    private func showShortcuts() {
        let s = model.settings
        let keys = s.showsMenuShortcuts
        undo.showShortcut(for: .undo, in: s.hotkeys, visible: keys)
        settings.showShortcut(for: .openSettings, in: s.hotkeys, visible: keys, fallback: (",", .command))
        for entry in [redo, explain, tileAll, restoreDesk] + (layouts.submenu?.items ?? []) + (snap.submenu?.items ?? []) { showShortcut(on: entry) }
    }

    func showShortcut(on entry: NSMenuItem) {
        entry.showShortcut(for: (entry.representedObject as? CommandBox)?.command, in: model.settings.hotkeys,
                           visible: model.settings.showsMenuShortcuts)
    }

    static func frontmostApp() -> (bundleID: String, name: String)? {
        guard let app = NSWorkspace.shared.frontmostApplication, app != .current,
              let bundleID = app.bundleIdentifier, !bundleID.isEmpty else { return nil }
        return (bundleID, app.localizedName ?? bundleID)
    }

    /// Where Finish Setup… opens: the page they left. Accessibility instead once permission that worked no longer does:
    /// it did earlier in this run, or they had got past that page, which takes a working one.
    var setupStep: Int {
        let accessibility = OnboardingView.accessibilityStep
        guard !tapFailed, let left = source.unfinishedSetup() else { return accessibility }
        if accessibilityGranted { return left }
        return accessibilityWorked ? accessibility : min(left, accessibility)
    }

    // MARK: - Actions

    @objc func runCommand(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? CommandBox else { return }
        source.run(box.command)
    }

    @objc private func undoLastMove() { source.run((undo.representedObject as? CommandBox)?.command ?? .undo) }
    @objc private func openSetup() { source.presenter()?.showOnboarding(startStep: setupStep) }
    @objc private func openSettings() { source.presenter()?.showSettings() }
    @objc private func openShortcuts() { source.presenter()?.showSettings(pane: .shortcuts) }
    @objc func openLayouts() {
        source.presenter()?.showSettings(pane: .splits)
        guard let entry = SettingsCatalog.entries.first(where: { $0.id == "splits/Named layouts" }) else { return }
        source.presenter()?.navigation.reveal(entry)
    }
    @objc private func resumeShortcuts() { model.settings.hotkeysEnabled = true }
    @objc private func checkForUpdates() { updates?.checkForUpdates() }
    @objc private func togglePause() { model.setTilingPaused?(!model.isTilingPaused) }

    @objc private func toggleTiling(_ sender: NSMenuItem) {
        guard let bundleID = sender.representedObject as? String, !model.isReplacingSettings else { return }
        if model.settings.autoTileExcludedBundleIDs.contains(bundleID) {
            model.settings.autoTileExcludedBundleIDs.removeAll { $0 == bundleID }
        } else {
            model.settings.autoTileExcludedBundleIDs.append(bundleID)
            source.stopTiling(bundleID)
        }
    }
}

/// `Command` is a Swift enum; menu items carry objects.
final class CommandBox: NSObject {
    let command: Command
    init(_ command: Command) { self.command = command }
}
