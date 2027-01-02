import AppKit
import SwiftUI
import TesseraCore

/// Opens the Settings and Onboarding windows. The app is `.regular` (Dock icon, can take focus)
/// only while one of them is open, and returns to `.accessory` when the last one closes.
@MainActor
final class WindowPresenter: NSObject, NSWindowDelegate {
    private let model: SettingsModel
    let navigation = SettingsNavigation()
    private let displays: SettingsDisplays
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var onboardingStartStep: Int?
    /// The snap setup is waiting for or has seen; the app delegate reports snaps to it.
    let setupSnap = SetupSnap()
    private(set) var settingsLevel = SettingsWindowLevel()
    /// Replaced by the native checks.
    var isPromptOnScreen: () -> Bool = SettingsWindowLevel.isPromptOnScreen
    private var promptWatch: Task<Void, Never>?

    init(model: SettingsModel, displays: [DisplayContext] = []) {
        self.model = model
        self.displays = SettingsDisplays(displays)
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appActivated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(systemPromptWillOpen), name: Permissions.willOpenSystemPrompt, object: nil)
    }

    /// Call when `DisplayService` reports a change so the Displays pane lists the current screens.
    func updateDisplays(_ displays: [DisplayContext]) {
        guard displays != self.displays.contexts else { return }
        self.displays.contexts = displays
    }

    /// Opens Settings, optionally on a specific pane (the menu's "Shortcuts…" item passes `.shortcuts`).
    func showSettings(pane: SettingsPane? = nil) {
        if let pane { navigation.pane = pane }
        let window = settingsWindow ?? makeSettingsWindow()
        settingsWindow = window
        updateSettingsWindowLevel()
        if window.isMiniaturized {
            window.deminiaturize(nil)
        } else if !window.isVisible {
            fitSettingsWindow(window)
        }
        present(window)
    }

    func updateSettingsWindowLevel() {
        guard let window = settingsWindow else { return }
        let level = settingsLevel.level(keepsOnTop: model.settings.keepsSettingsOnTop)
        if window.level != level { window.level = level }
    }

    @objc private func appActivated(_ note: Notification) {
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        activated(app?.bundleIdentifier)
    }

    func activated(_ bundleID: String?) {
        settingsLevel.activated(bundleID)
        updateSettingsWindowLevel()
        watchForPrompt()
    }

    @objc private func systemPromptWillOpen() {
        settingsLevel.systemPromptWillOpen()
        updateSettingsWindowLevel()
        watchForPrompt()
    }

    /// Settings goes back up once the prompt has gone, which no notification says.
    private func watchForPrompt() {
        promptWatch?.cancel()
        promptWatch = Task { @MainActor [weak self] in
            while self?.settingsLevel.isWaiting == true {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                settingsLevel.looked(promptOnScreen: isPromptOnScreen())
                updateSettingsWindowLevel()
            }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard notification.object as? NSWindow === settingsWindow else { return }
        settingsLevel.settingsBecameKey()
        updateSettingsWindowLevel()
    }

    var isSettingsVisible: Bool { settingsWindow?.isVisible == true }
    /// A window in the Dock counts: the app must keep its Dock icon so that window can come back.
    var hasVisibleWindow: Bool { [settingsWindow, onboardingWindow].contains { $0?.isVisible == true || $0?.isMiniaturized == true } }

    /// `startStep` 1 jumps straight to the Accessibility step (used when permission is missing).
    func showOnboarding(startStep: Int = 0, activate: Bool = true) {
        let clampedStep = OnboardingView.Step(resuming: startStep).rawValue
        if let window = onboardingWindow, window.isVisible || window.isMiniaturized,
           (SetupProgress().openStep ?? onboardingStartStep) == clampedStep {
            if window.isMiniaturized { window.deminiaturize(nil) }
            if activate { present(window, activate: true) }
            return
        }
        onboardingStartStep = clampedStep
        setupSnap.reset()
        // Over the window that just moved, without taking its focus.
        setupSnap.onResult = { [weak self] in
            guard let window = self?.onboardingWindow, window.isVisible else { return }
            window.orderFrontRegardless()
        }
        let view = OnboardingView(startStep: clampedStep, model: model, snap: setupSnap) { [weak self] in
            self?.onboardingWindow?.close()
        }
        let controller = NSHostingController(rootView: view)
        if let window = onboardingWindow {
            window.contentViewController = controller
            present(window, activate: activate)
        } else {
            let window = makeWindow(title: "Welcome to Tessera", controller: controller)
            onboardingWindow = window
            present(window, activate: activate)
        }
    }

    /// Brings a setup in progress to the front, even from the Dock. False when there is none.
    func bringSetupForward() -> Bool {
        guard let window = onboardingWindow, window.isVisible || window.isMiniaturized else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        present(window)
        return true
    }

    private func makeSettingsWindow() -> NSWindow {
        // Read the screens here, before the first draw, so no pane reads AppKit while SwiftUI builds it.
        ScreenNames.refresh()
        let controller = NSHostingController(rootView: SettingsView(model: model, navigation: navigation, displayModel: displays))
        // The view reports its tallest pane as intrinsic height, taller than the screen. AppKit then keeps the
        // oversized view bottom-anchored and the top (sidebar, pane header) is clipped under the title bar.
        // Size the window here and let the view fill it instead.
        controller.sizingOptions = []
        let window = makeWindow(title: "Tessera Settings", controller: controller, resizable: true)
        // A slim title bar: the sidebar button and, centred where the title would be, the search field. The title
        // stays for the Window menu and VoiceOver; the sidebar's foot shows the app's name instead.
        window.toolbarStyle = .unifiedCompact
        window.titleVisibility = .hidden
        window.collectionBehavior.insert(.fullScreenNone)
        window.center()
        window.setFrameAutosaveName("TesseraSettings")
        fitSettingsWindow(window)
        return window
    }

    /// Fit the Settings window's minimum/preferred size to the screen it is on while allowing user resizing
    /// (for Large Text, Display Zoom, and dense editors like Cycles, Shortcuts, and Learned Splits).
    private func fitSettingsWindow(_ window: NSWindow) {
        let screen = window.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let preferred = NSSize(width: min(SettingsView.width, max(1, visible.width - 40)),
                               height: min(SettingsView.height, max(1, visible.height - 60)))
        let minSize = NSSize(width: min(760, preferred.width), height: min(540, preferred.height))
        let maxSize = NSSize(width: max(preferred.width, visible.width - 24),
                             height: max(preferred.height, visible.height - 24))
        window.contentMinSize = minSize
        window.contentMaxSize = maxSize
        let current = window.contentRect(forFrameRect: window.frame).size
        let hasSavedFrame = UserDefaults.standard.string(forKey: "NSWindow Frame TesseraSettings") != nil
        let clamped = NSSize(width: min(max(current.width, minSize.width), maxSize.width),
                             height: min(max(current.height, minSize.height), maxSize.height))
        let target = hasSavedFrame ? clamped : preferred
        if current != target {
            let top = window.frame.maxY
            window.setContentSize(target)
            window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top))
        }
        if !visible.contains(window.frame) {
            if NSScreen.screens.contains(where: { $0.visibleFrame.contains(window.frame) }) { return }
            window.center()
        }
    }

    private func makeWindow(title: String, controller: NSViewController, resizable: Bool = false) -> NSWindow {
        let window = NSWindow(contentViewController: controller)
        window.title = title
        window.styleMask = resizable ? [.titled, .closable, .miniaturizable, .resizable] : [.titled, .closable, .miniaturizable]
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }

    private func present(_ window: NSWindow, activate: Bool = true) {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        // Autosaved windows reopen where the user left them.
        if !window.isVisible, window.frameAutosaveName.isEmpty { window.center() }
        if activate {
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            NSApp.activate()
        } else if !window.isVisible {
            window.orderFront(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        // Closing setup (its last button, Esc or the close button) stops it opening by itself; quitting the app does not close windows,
        // so a "Quit & Reopen" keeps the saved step and setup resumes there.
        if closing === onboardingWindow {
            setupSnap.listeningSince = nil
            SetupProgress().windowClosed()
            onboardingStartStep = nil
        }
        // A drag cut short by the window closing never reports its end: release the save it was holding.
        if closing === settingsWindow {
            model.isAdjusting = false
            navigation.clearSearch()
        }
        let stillOpen = [settingsWindow, onboardingWindow].contains {
            $0 !== closing && ($0?.isVisible == true || $0?.isMiniaturized == true)
        }
        if !stillOpen { NSApp.setActivationPolicy(.accessory) }
        // A menu-bar app spends most of its life with these closed: let the window and its SwiftUI tree go once
        // the close finishes, so they don't stay resident. The show… methods rebuild them; navigation, settings
        // and the autosaved frame live outside the window and carry over.
        Task { @MainActor [weak self] in
            guard let self, !closing.isVisible else { return }
            if closing === settingsWindow { settingsWindow = nil }
            if closing === onboardingWindow { onboardingWindow = nil }
        }
    }
}
