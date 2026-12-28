import AppKit
import Carbon
import os
import Sparkle
import TesseraCore

final class HeldSettingsFile: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    let release = DispatchSemaphore(value: 0)
    private let waiting = OSAllocatedUnfairLock(initialState: false)
    var reached: Bool { waiting.withLock { $0 } }

    init(_ url: URL) { presentedItemURL = url }

    func relinquishPresentedItem(toWriter writer: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
        waiting.withLock { $0 = true }
        _ = release.wait(timeout: .now() + 8)
        writer(nil)
    }
}

@main @MainActor
final class QuitFixture: NSObject {
    let mode: String
    let file: URL
    let blockedCopy: URL
    let store: SettingsStore
    let delegate = AppDelegate()
    let held: HeldSettingsFile
    var sawChoice = false
    var clock = ContinuousClock.now
    var editedDuringQuit = false
    var receivedEarlyLogout = false

    init(mode: String, folder: URL) {
        self.mode = mode
        file = folder.appendingPathComponent("settings.json")
        blockedCopy = folder.appendingPathComponent("previous.json")
        store = SettingsStore(fileURL: file)
        held = HeldSettingsFile(file)
    }

    static func main() {
        if CommandLine.arguments[1] == "cover" { runCover(); return }
        let fixture = QuitFixture(mode: CommandLine.arguments[1], folder: URL(fileURLWithPath: CommandLine.arguments[2]))
        let mode = fixture.mode
        DispatchQueue.global().asyncAfter(deadline: .now() + 14) {
            FileHandle.standardError.write(Data("FAIL \(mode): fixture exceeded its deadline\n".utf8))
            exit(1)
        }
        let app = NSApplication.shared
        _ = app.setActivationPolicy(mode == "front" ? .accessory : .prohibited)
        app.finishLaunching()
        let windowTimer = Timer(timeInterval: 0.025, repeats: true) { [fixture] _ in
            MainActor.assumeIsolated { fixture.observeChoice() }
        }
        RunLoop.main.add(windowTimer, forMode: .common)
        RunLoop.main.add(windowTimer, forMode: .modalPanel)
        Task { await fixture.start(app) }
        app.run()
    }

    func start(_ app: NSApplication) async {
        do {
            try await store.save(.defaults)
            let refusesSave = mode == "protected" || mode == "floating-settings"
            if refusesSave {
                try Data(#"{"schemaVersion":999}"#.utf8).write(to: file, options: .atomic)
                _ = await store.load()
            }
            delegate.model.settings.learnSplits = false
            let coordinator = delegate.prepareCoordinator(store: store)
            if mode == "update" { testUpdateAbort(); return }
            if mode == "clean" {
                finish(delegate.applicationShouldTerminate(app) == .terminateNow, "clean Quit completed in the original request")
                return
            }
            if mode == "deadline" { verifyQuitAtSaveBoundary(); return }
            if mode == "import-pending" || mode == "cancel-import" {
                try await verifyImportWithPendingEdit(coordinator)
                return
            }
            if !refusesSave { NSFileCoordinator.addFilePresenter(held) }
            if mode == "import" {
                try await testImportFailure(coordinator)
                return
            }
            // A settings-only edit. The real event tap and desktop recovery services never start.
            var next = coordinator.model.settings
            next.hudSeconds = 5
            coordinator.model.onChange = nil
            coordinator.model.settings = next
            coordinator.scheduleSave(next)
            if mode == "floating-settings" { coordinator.presenter.showSettings() }
            app.delegate = delegate
            if mode == "logout-during" { installQuitEventHandler() }
            if !["keep", "retry", "protected", "front", "centre", "floating-settings", "active-space"].contains(mode) {
                NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                       object: app, queue: .main) { [self] _ in
                    MainActor.assumeIsolated {
                        let closedInTime = sawChoice && Self.keepButtons.isEmpty && ContinuousClock.now - clock < .seconds(4)
                        if mode == "newest" || mode == "logout-during" || mode == "saved-later" {
                            verifyTermination()
                        } else if mode == "discard" {
                            let saved = try? SettingsStore.decode(Data(contentsOf: file)).settings
                            finish(closedInTime && saved == .defaults, "Quit Without Saving left the file unchanged")
                        } else {
                            finish(closedInTime, "quit dismissed the open choice and completed within its deadline")
                        }
                    }
                }
            }
            // Enter AppKit's termination loop from a run-loop source, like a menu command.
            clock = .now
            RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        } catch { finish(false, String(describing: error)) }
    }

    func observeChoice() {
        if (mode == "newest" || mode == "logout-during"), held.reached, !editedDuringQuit {
            editedDuringQuit = true
            if mode == "newest" { editAndRelease() }
            else { Self.sendSystemQuit(reason: kAEReallyLogOut) }
        }
        guard mode != "import", !sawChoice, let button = Self.keepButtons.first else { return }
        sawChoice = true
        if mode == "newest" || mode == "logout-during" {
            finish(false, "quit asked after a newer save or an in-flight logout")
            return
        }
        clock = .now
        if ["front", "centre", "saved-later", "floating-settings", "active-space"].contains(mode) {
            verifyPresentedChoice(button)
            return
        }
        if mode == "protected" {
            let correctCopy = Self.containsText("Tessera couldn’t finish writing your settings.", in: button.window?.contentView)
            finish(correctCopy && delegate.model.retrySave == nil, "save refusal did not invite a retry")
            return
        }
        guard held.reached else { finish(false, "the flush did not reach the held file"); return }
        if mode == "discard" {
            guard let discard = Self.button("Quit Without Saving", in: button.window?.contentView) else {
                finish(false, "the quit choice has no discard button")
                return
            }
            discard.performClick(nil)
            return
        }
        if mode == "keep" || mode == "retry" {
            guard delegate.applicationShouldTerminate(NSApp) == .terminateCancel, Self.keepButtons == [button] else {
                finish(false, "a second manual quit changed the alert")
                return
            }
            if mode == "retry" {
                do {
                    try FileManager.default.moveItem(at: file, to: blockedCopy)
                    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
                } catch { finish(false, String(describing: error)); return }
            }
            guard button.target === delegate else { finish(false, "the Keep button is missing its delegate action"); return }
            button.performClick(nil)
            held.release.signal()
            NSFileCoordinator.removeFilePresenter(held)
            Task { await verifyResumedSave() }
        } else {
            let reason: UInt32? = switch mode {
            case "logout": kAEReallyLogOut
            case "restart": kAERestart
            case "shutdown": kAEShutDown
            default: nil
            }
            if mode == "sparkle" {
                let updater = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil).updater
                UpdateService.shared.updaterWillRelaunchApplication(updater)
            }
            installQuitEventHandler()
            Self.sendSystemQuit(reason: reason)
            let timeout = Timer(timeInterval: 4, repeats: false) { [self] _ in
                MainActor.assumeIsolated { finish(false, "quit did not get past the displayed quit choice") }
            }
            RunLoop.main.add(timeout, forMode: .common)
            RunLoop.main.add(timeout, forMode: .modalPanel)
        }
    }

    private func installQuitEventHandler() {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(receiveQuit(_:reply:)),
                                                      forEventClass: kCoreEventClass, andEventID: kAEQuitApplication)
    }

    @objc private func receiveQuit(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        receivedEarlyLogout = !sawChoice && ContinuousClock.now - clock < .seconds(2)
        // Enter AppKit while its manager is dispatching the synthetic quit Apple event.
        NSApp.terminate(nil)
    }

    private func verifyResumedSave() async {
        var retried = false
        while .now - clock < .seconds(3) {
            if mode == "retry", !retried, let error = delegate.model.saveError {
                guard error.hasPrefix("Choose a regular settings file. Saved a recovery copy as “settings.unsaved-"),
                      let retry = delegate.model.retrySave else {
                    finish(false, "the resumed save did not offer the normal error and Retry")
                    return
                }
                do {
                    try FileManager.default.removeItem(at: file)
                    try FileManager.default.moveItem(at: blockedCopy, to: file)
                } catch { finish(false, String(describing: error)); return }
                retry()
                retried = true
            }
            if let data = try? Data(contentsOf: file), (try? SettingsStore.decode(data).settings.hudSeconds) == 5 {
                finish(mode != "retry" || retried, "Keep Tessera Open resumed the timed-out save")
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        finish(false, "Keep Tessera Open stranded the pending edit")
    }

    private func testImportFailure(_ coordinator: Coordinator) async throws {
        let source = file.deletingLastPathComponent().appendingPathComponent("import.json")
        try JSONEncoder().encode(TesseraSettings.defaults).write(to: source)
        let reviewed = try await store.importSettings(from: source)
        // Changed bytes make the coordinated replacement fail without touching the original.
        try Data("changed settings".utf8).write(to: file, options: .atomic)
        let applying = Task { try await coordinator.model.applyReviewedImport?(reviewed) }
        while !held.reached { try await Task.sleep(for: .milliseconds(20)) }
        let quit = Task { await coordinator.flushSave() }
        await Task.yield()
        held.release.signal()
        NSFileCoordinator.removeFilePresenter(held)
        let result = await applying.result
        if case .success = result { finish(false, "fixture import did not fail") }
        finish(await quit.value == .importFailed, "quit waited for the import and reported its failure")
    }

    private func testUpdateAbort() {
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        let service = UpdateService.shared
        service.updaterWillRelaunchApplication(controller.updater)
        service.updater(controller.updater, didAbortWithError: CocoaError(.fileWriteUnknown))
        let abortReset = !service.isRelaunchingForUpdate
        service.updaterWillRelaunchApplication(controller.updater)
        (service as SPUUpdaterDelegate).updater?(controller.updater, didFinishUpdateCycleFor: .updates, error: nil)
        finish(abortReset && !service.isRelaunchingForUpdate,
               "Sparkle cleared the relaunch flag on abort \(abortReset) and at cycle end \(!service.isRelaunchingForUpdate)")
    }

    static func sendSystemQuit(reason: UInt32?) {
        let process = ProcessInfo.processInfo.processIdentifier
        // Sending an Apple event to our own PID dispatches on the sending thread.
        RunLoop.main.perform(inModes: [.default]) {
            let event = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: kAEQuitApplication,
                                               targetDescriptor: NSAppleEventDescriptor(processIdentifier: process),
                                               returnID: -1, transactionID: 0)
            if let reason { event.setAttribute(NSAppleEventDescriptor(enumCode: reason), forKeyword: kAEQuitReason) }
            do { _ = try event.sendEvent(options: .noReply, timeout: 1) }
            catch { print("FAIL sending fixture quit event: \(error)"); exit(1) }
        }
    }

    private static func button(_ name: String, in view: NSView?) -> NSButton? {
        if let button = view as? NSButton, button.title == name { return button }
        return view?.subviews.lazy.compactMap { button(name, in: $0) }.first
    }

    private static func containsText(_ text: String, in view: NSView?) -> Bool {
        if let label = view as? NSTextField, label.stringValue == text { return true }
        return view?.subviews.contains { containsText(text, in: $0) } == true
    }

    static var keepButtons: [NSButton] {
        NSApp.windows.filter(\.isVisible).compactMap { button("Keep Tessera Open", in: $0.contentView) }
    }

    func finish(_ passed: Bool, _ description: String) {
        FileHandle.standardOutput.write(Data("\(passed ? "PASS" : "FAIL") \(mode): \(description)\n".utf8))
        exit(passed ? 0 : 1)
    }
}
