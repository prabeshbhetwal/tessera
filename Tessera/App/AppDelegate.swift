import AppKit
import os
import TesseraCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    nonisolated static let urlAutomationEnabledKey = "urlAutomationEnabled"
    private static let maxPendingURLs = 8
    let model = SettingsModel()
    /// Initialised only after the single-instance check and after the event tap has started.
    private var updates: UpdateService?
    private(set) var coordinator: Coordinator?
    var statusItem: StatusItemController?
    var helpCenter: HelpCenter?
    var permissionObserver: NSObjectProtocol?
    private var postStartTask: Task<Void, Never>?
    /// Links delivered during startup or while an earlier link runs.
    private var pendingURLs: [URL] = []
    private var drainingURLs = false
    private var readyForURLs = false
    /// CLI endpoint; started only after the single-instance and settings-directory guards succeed.
    private var socketServer: SocketServer?
    let log = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "app")
    private enum QuitState {
        case idle
        case saving(system: Bool)
        case choosing(NSAlert, SettingsQuitSave.Outcome)
        case approved
    }
    private var quitState: QuitState = .idle
    /// The event tap failed and the alert has shown; it shows again only after a start succeeds or the grant is lost.
    var tapFailing = false
    /// Last Accessibility state handled by `permissionChanged`, avoiding repeated untrusted prompts.
    var lastAccessibilityGranted: Bool?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if SettingsSnapshots.runIfRequested() { return }
        #endif
        guard let fileURL = Self.settingsURL() else {
            // Without it every command would answer "still starting up" for good: say so and quit instead.
            log.fault("no Application Support directory")
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "Tessera can’t store its settings"
            alert.informativeText = "macOS didn’t give Tessera an Application Support folder, so it can’t save "
                + "or load settings. Tessera will quit."
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        // Weak here too, or the strong capture makes every `[weak self]` stored below meaningless.
        Task { [weak self] in
            guard let self else { return }
            // Wait briefly for an exiting copy during Sparkle relaunch or "Quit & Reopen" before treating it as live.
            if await self.anotherInstanceIsRunning() {
                NSApp.terminate(nil)
                return
            }
            #if TESSERA_DIAGNOSTICS
            // After the guard, so two copies never share one folder of reports.
            Diagnostics.start(SentryBackend())
            #endif
            let launched = Diagnostics.begin(.launch)
            let ranBefore = Self.hasRunBefore(Self.ownPreferences())
            // After the single-instance guard, whose short startup window the socket also handles.
            let socketServer = SocketServer()
            self.socketServer = socketServer
            if !Self.isPrivateBuild { socketServer.start() }
            let store = SettingsStore(fileURL: fileURL)
            let loaded = await store.load()
            let initialLaunchAtLogin = loaded.settings.launchAtLogin
            model.settings = await Self.startingSettings(loaded, ranBefore: ranBefore, store: store)
            applyAppearance(model.settings.appearance)

            let coordinator = prepareCoordinator(store: store)
            coordinator.onSettingsChange = { [weak self] in self?.applyAppSettings($0) }
            coordinator.onPermissionLost = { [weak self] in
                guard let self else { return }
                // The tap callback comes from another thread and can predate a fresh grant: avoid wiping split state
                // or opening Onboarding when Accessibility is already trusted.
                if Permissions.isAccessibilityTrusted {
                    if self.coordinator?.restartTap() == false { self.tapFailed() } else { self.tapWorks() }
                } else {
                    self.permissionChanged(false)
                }
            }
            wireHelp(coordinator)
            wireSetup(coordinator)
            coordinator.rememberDesks(in: fileURL.deletingLastPathComponent().appendingPathComponent("desks.json"))
            CommandBridge.layoutNames = { [weak self] in self?.model.settings.namedLayouts.map(\.name) ?? [] }
            CommandBridge.cycleNames = { [weak self] in self?.model.settings.cycles.map(\.name) ?? Cycle.defaults.map(\.name) }
            if let refusal = loaded.saveRefusal {
                model.saveError = loaded.notice?.message ?? refusal.localizedDescription
                model.retrySave = nil
            }

            // Start the event tap before menu bar, Sparkle, Login Items XPC, or CLI link repair.
            let trusted = Permissions.isAccessibilityTrusted
            let tapStarted = trusted && coordinator.start()
            CommandBridge.executor = coordinator.executor
            launched(tapStarted ? .done : .refused)
            if loaded.notice != nil { Diagnostics.report(.settingsNotLoadedCleanly) }

            statusItem = makeStatusItem(accessibilityGranted: tapStarted, tapFailed: trusted && !tapStarted)
            observePermission(trusted: trusted)

            let setupStep = SetupProgress().launchStep(triggerWorks: tapStarted, accessibilityMissing: !trusted)
            if tapStarted {
                lastAccessibilityGranted = true
                tapWorks()
            } else if trusted {
                lastAccessibilityGranted = true
                tapFailed()
            } else {
                lastAccessibilityGranted = false
                setTriggerAccess(.missing)
            }
            if let setupStep { coordinator.presenter.showOnboarding(startStep: setupStep) }
            readyForURLs = true
            drainURLs()
            // Show any non-fatal settings-repair notice after startup completes so a modal never blocks
            // login-time event-tap registration, permission observation, or queued URL automation.
            if let notice = loaded.notice {
                Task { @MainActor [weak self] in self?.showSettingsNotice(notice) }
            }
            schedulePostStartTasks(initialLaunchAtLogin: initialLaunchAtLogin)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // With the menu bar icon hidden, relaunching is the way back to Settings. Setup in progress comes first.
        if let presenter = coordinator?.presenter, !presenter.bringSetupForward() { presenter.showSettings() }
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) { recheckAccessibility() }

    func prepareCoordinator(store: SettingsStore) -> Coordinator {
        let coordinator = Coordinator(model: model, store: store)
        coordinator.onSettingsSaved = { [weak self] in
            guard let self, case .choosing(_, let outcome) = quitState,
                  outcome != .importFailed, self.coordinator?.lastImportFailed != true else { return }
            finishManualQuit(NSApp)
        }
        self.coordinator = coordinator
        return coordinator
    }

    /// Writes a settings change still waiting on its debounce (an edit just before Quit or a Sparkle relaunch).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if case .approved = quitState { return .terminateNow }
        guard let coordinator else { return .terminateNow }
        let system = !SettingsQuitSave.canAskToQuit(event: NSAppleEventManager.shared().currentAppleEvent,
                                                    relaunchingForUpdate: UpdateService.shared.isRelaunchingForUpdate)
        switch quitState {
        case .saving(let systemPending):
            guard system || systemPending else { return .terminateCancel }
            quitState = .saving(system: true)
            return .terminateLater
        case .choosing(let alert, _):
            if !system {
                raiseQuitChoice(alert, sender: sender)
                return .terminateCancel
            }
            dismissQuitChoice()
        case .idle, .approved:
            break
        }
        guard coordinator.hasPendingSettingsWork || coordinator.lastImportFailed else { return .terminateNow }
        quitState = .saving(system: system)
        let deadline = ContinuousClock.now + .seconds(2)
        Task {
            var outcome = SettingsQuitSave.Outcome.timedOut
            var importFailed = false
            while .now < deadline {
                outcome = await SettingsQuitSave.run(timeout: ContinuousClock.now.duration(to: deadline)) {
                    await coordinator.flushSave()
                }
                importFailed = importFailed || outcome == .importFailed
                guard outcome == .saved || outcome == .importFailed, coordinator.hasPendingSettingsWork else { break }
                outcome = .timedOut
            }
            guard case .saving(let systemPending) = quitState else { return }
            quitState = .idle
            let decision = outcome.resolving(pending: coordinator.hasPendingSettingsWork,
                                             importFailed: importFailed || coordinator.lastImportFailed)
            if systemPending {
                sender.reply(toApplicationShouldTerminate: true)
            } else if decision == .saved {
                finishManualQuit(sender)
            } else {
                confirmQuit(decision, sender: sender)
            }
        }
        // Leave the event loop open for system quit events while a manual quit saves.
        return system ? .terminateLater : .terminateCancel
    }

    private func confirmQuit(_ outcome: SettingsQuitSave.Outcome, sender: NSApplication) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = outcome == .importFailed ? "Settings import couldn’t finish" : "Your settings haven’t been saved"
        alert.informativeText = outcome.message
        let keep = alert.addButton(withTitle: "Keep Tessera Open")
        let quit = alert.addButton(withTitle: "Quit Without Saving")
        alert.layout()
        keep.target = self
        keep.action = #selector(keepTesseraOpen)
        quit.target = self
        quit.action = #selector(quitWithoutSaving)
        quit.keyEquivalent = ""
        quitState = .choosing(alert, outcome)
        alert.window.styleMask.remove(.closable)
        alert.window.level = .modalPanel
        alert.window.collectionBehavior = [.moveToActiveSpace, .canJoinAllApplications]
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? sender.keyWindow?.screen ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            let size = alert.window.frame.size
            alert.window.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
        }
        raiseQuitChoice(alert, sender: sender)
    }

    private func raiseQuitChoice(_ alert: NSAlert, sender: NSApplication) {
        if sender.activationPolicy() == .accessory { sender.setActivationPolicy(.regular) }
        // Without activation AppKit can leave an already visible alert behind a peer at the
        // same level. Reorder the same panel on repeat Quit, preserving its buttons and level.
        if alert.window.isVisible && !sender.isActive { alert.window.orderOut(nil) }
        alert.window.makeKeyAndOrderFront(nil)
        alert.window.orderFrontRegardless()
        sender.activate()
    }

    private func dismissQuitChoice() {
        guard case .choosing(let alert, _) = quitState else { return }
        alert.window.orderOut(nil)
        quitState = .idle
        coordinator?.lastImportFailed = false
        if NSApp.activationPolicy() == .regular, coordinator?.presenter.hasVisibleWindow == false {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    @objc private func keepTesseraOpen() {
        dismissQuitChoice()
        coordinator?.resumeSaveAfterQuit()
    }

    @objc private func quitWithoutSaving() {
        finishManualQuit(NSApp)
    }

    private func finishManualQuit(_ sender: NSApplication) {
        dismissQuitChoice()
        quitState = .approved
        sender.terminate(nil)
        quitState = .idle
    }

    func applicationWillTerminate(_ notification: Notification) {
        readyForURLs = false
        pendingURLs.removeAll()
        postStartTask?.cancel()
        postStartTask = nil
        if let permissionObserver {
            Permissions.syncAccessibilityTrust(nil, for: permissionObserver)
            DistributedNotificationCenter.default().removeObserver(permissionObserver)
            self.permissionObserver = nil
        }
        socketServer?.stop()
        coordinator?.stop()
        Diagnostics.finish()
    }

    /// `tessera://` URLs (M2 spec §5): fire-and-forget; errors are logged and shown in the HUD.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard acceptsURLAutomation else { return }
        pendingURLs.append(contentsOf: urls.prefix(Self.maxPendingURLs - pendingURLs.count))
        drainURLs()
    }

    private var acceptsURLAutomation: Bool {
        UserDefaults.standard.bool(forKey: Self.urlAutomationEnabledKey)
    }

    private func drainURLs() {
        guard readyForURLs, !drainingURLs, !pendingURLs.isEmpty, let coordinator else { return }
        drainingURLs = true
        Task {
            defer { drainingURLs = false }
            while readyForURLs, acceptsURLAutomation, !pendingURLs.isEmpty {
                await handle(pendingURLs.removeFirst(), with: coordinator)
            }
            pendingURLs.removeAll()
        }
    }

    private func handle(_ url: URL, with coordinator: Coordinator) async {
        let command: Command
        do {
            command = try CommandParser.parse(url: url)
        } catch {
            let message = if case let CommandParseError.invalid(m) = error { m } else { error.localizedDescription }
            log.notice("Rejected automation URL: \(message, privacy: .private)")
            // Never reflect arbitrary webpage-supplied URL text into the screen-wide HUD.
            coordinator.showHUD("Couldn’t run that Tessera link.", always: true)
            return
        }
        // URLs have a narrower command list than trusted local automation.
        switch command {
        case .apply, .cycle, .columns, .moveToDisplay, .tileWindows, .tileEvenly, .rememberSplit,
             .explain, .undo, .redo, .openSettings, .applyLayout:
            await coordinator.run(command, source: .automation)
        case .exportSettings, .importSettings, .listDisplays, .describeWindow, .forgetSplit, .undoAndSkipAutoTile, .soloWindow,
             .saveLayout, .restoreDesk, .finishDrag:
            log.notice("Refused restricted automation URL command")
        }
    }

    /// The coach hears every command result, split watcher event and What Just Happened? request.
    private func wireHelp(_ coordinator: Coordinator) {
        let help = HelpCenter(
            model: model, displays: coordinator.displays, executor: coordinator.executor,
            presenter: coordinator.presenter,
            showHUD: { [weak coordinator] in coordinator?.showHUD($0) },
            showAlertHUD: { [weak coordinator] in coordinator?.showHUD($0, always: true) },
            isRingOpen: { [weak coordinator] in coordinator?.isRingOpen ?? false })
        helpCenter = help
        coordinator.executor.onEvent = { [weak help] in help?.record($0) }
        coordinator.executor.splitWatcher.onHelpEvent = { [weak help] in help?.record($0) }
        coordinator.executor.onExplain = { [weak help] in help?.explainLatest() }
    }

    private func makeStatusItem(accessibilityGranted: Bool, tapFailed: Bool) -> StatusItemController {
        StatusItemController(model: model, accessibilityGranted: accessibilityGranted, tapFailed: tapFailed,
                             source: menuSource())
    }

    /// Startup work deferred past event-tap registration: Sparkle, CLI symlink repair and Login Items XPC.
    private func schedulePostStartTasks(initialLaunchAtLogin: Bool) {
        postStartTask?.cancel()
        postStartTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled, !Self.isPrivateBuild else { return }

            let updates = UpdateService.shared
            // Sparkle's alert can change "install automatically"; the write saves like a Settings edit, and the
            // re-apply that follows matches what Sparkle already holds, so it never echoes back.
            updates.onInstallAutomaticallyChange = { [weak self] in self?.model.settings.updates.installAutomatically = $0 }
            self.updates = updates
            statusItem?.attachUpdates(updates)
            updates.apply(model.settings.updates)

            switch CLIInstaller.repairIfStale() {
            case .success(let link)?: log.info("repointed \(link.path, privacy: .public) at this build")
            case .failure(let error)?:
                log.error("CLI link repair failed: \(error.localizedDescription, privacy: .public)")
                Diagnostics.report(.commandLineLinkFailed, error)
            case nil: break
            }

            // Through the model's read generation, so a newer read, an edit or an import made meanwhile wins.
            _ = await model.refreshLoginStatus(expectedInitial: initialLaunchAtLogin) {
                await Task.detached(priority: .utility) { SettingsModel.readLoginItemStatus() }.value
            }
        }
    }

    /// App-level settings that live outside the coordinator: the menu bar item, the windows' appearance and updates.
    private func applyAppSettings(_ settings: TesseraSettings) {
        statusItem?.apply(settings)
        updates?.apply(settings.updates)
        applyAppearance(settings.appearance)
    }

    private func applyAppearance(_ mode: AppearanceMode) {
        let appearance: NSAppearance? = switch mode {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        if NSApp.appearance != appearance { NSApp.appearance = appearance }
    }

    private func anotherInstanceIsRunning() async -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let myPID = ProcessInfo.processInfo.processIdentifier
        let myLaunch = NSRunningApplication.current.launchDate
        func liveOthers() -> [NSRunningApplication] {
            NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { other in
                guard other.processIdentifier != myPID, !other.isTerminated else { return false }
                // Break ties deterministically on simultaneous double-launch so both copies never quit each other.
                if let launched = other.launchDate, let myLaunch, launched != myLaunch { return launched < myLaunch }
                return other.processIdentifier < myPID
            }
        }
        var others = liveOthers()
        guard !others.isEmpty else { return false }
        // A dying instance (Sparkle relaunch or "Quit & Reopen" flushing settings) stays non-terminated for up to ~2.5 s.
        let deadline = ContinuousClock.now + .milliseconds(2_500)
        while !others.isEmpty, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            others = liveOthers()
        }
        others.first?.activate()
        return !others.isEmpty
    }

    /// What load did to the settings file: reset, repaired, or left alone with saving off for this run.
    private func showSettingsNotice(_ notice: (title: String, message: String)) {
        let alert = NSAlert()
        alert.messageText = notice.title
        alert.informativeText = notice.message
        alert.runModal()
    }

    /// True in Tessera Diagnostics, the private developer build that reports to Sentry. It keeps settings and desks of
    /// its own, and leaves the installed Tessera's command-line tool and updates alone.
    #if TESSERA_DIAGNOSTICS
    static let isPrivateBuild = true
    #else
    static let isPrivateBuild = false
    #endif

    static func settingsURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(isPrivateBuild ? "Tessera Diagnostics" : "Tessera", isDirectory: true)
            .appendingPathComponent("settings.json")
    }
}
