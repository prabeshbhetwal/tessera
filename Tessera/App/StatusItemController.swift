import AppKit
import Combine
import TesseraCore

/// The menu bar item, in AppKit.
///
/// SwiftUI's `MenuBarExtra` rebuilt its menu from observed state and dropped every item that read that
/// state once it changed after launch, leaving only Quit; its `isInserted` binding also once looped and
/// froze the app. An `NSStatusItem` whose menu is refreshed each time it opens has neither problem.
///
/// The icon comes from settings (General › Menu bar); `MenuBarMenu` holds the items.
@MainActor
final class StatusItemController {
    /// Drives the icon and which items are enabled. Set by the app delegate.
    var accessibilityGranted = Permissions.isAccessibilityTrusted {
        didSet {
            menu.accessibilityGranted = accessibilityGranted
            if accessibilityGranted != oldValue { updateIcon() }
        }
    }
    /// Accessibility reads as granted but the event tap can't be created (a stale entry). Set by the app delegate.
    var tapFailed = false {
        didSet {
            menu.tapFailed = tapFailed
            if tapFailed != oldValue { updateIcon() }
        }
    }

    /// Mirrors `UpdateService.updateWaiting`, so the badge appears without the menu being opened.
    private var updateWaiting = false {
        didSet {
            menu.updateWaiting = updateWaiting
            if updateWaiting != oldValue { updateIcon() }
        }
    }
    private var waitingSubscription: AnyCancellable?

    /// Mirrors Settings › Shortcuts › master switch, so the icon carries a pause badge while hotkeys are paused.
    private var hotkeysOn = true {
        didSet { if hotkeysOn != oldValue { updateIcon() } }
    }

    private let menu: MenuBarMenu
    private let item: NSStatusItem = {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.isVisible = false
        return item
    }()
    private var icon: MenuBarIcon = .tiles

    init(model: SettingsModel, updates: UpdateService? = nil,
         accessibilityGranted: Bool = Permissions.isAccessibilityTrusted, tapFailed: Bool = false,
         source: MenuBarMenu.Source) {
        menu = MenuBarMenu(model: model, source: source)
        menu.accessibilityGranted = accessibilityGranted
        menu.tapFailed = tapFailed
        self.accessibilityGranted = accessibilityGranted
        self.tapFailed = tapFailed
        self.hotkeysOn = model.settings.hotkeysEnabled
        self.icon = model.settings.menuBarIcon
        item.menu = menu.menu
        item.autosaveName = "TesseraStatusItem"
        updateIcon()
        item.isVisible = model.settings.showMenuBarIcon
        if let updates { attachUpdates(updates) }
    }

    /// Attaches `UpdateService` once post-start deferred initialisation creates it.
    func attachUpdates(_ updates: UpdateService) {
        guard menu.updates !== updates else { return }
        menu.updates = updates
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

    private func updateIcon() {
        let healthy = accessibilityGranted && !tapFailed
        item.button?.image = healthy
            // Paused hotkeys badge the chosen picture rather than replace it, so the picker always shows its effect;
            // the trigger itself still works.
            ? icon.image(paused: !hotkeysOn, updateWaiting: updateWaiting)
            : NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Tessera needs permission")?
                .withSymbolConfiguration(.init(paletteColors: [.systemOrange]))
    }
}
