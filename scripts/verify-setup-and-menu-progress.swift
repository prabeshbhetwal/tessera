import AppKit
import ServiceManagement
import SwiftUI
import TesseraCore

/// Preferences that outlive a "launch" but never reach this Mac's.
private final class MemoryDefaults: UserDefaults {
    var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func set(_ value: Int, forKey key: String) { values[key] = value }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values[key] = nil }
    override func synchronize() -> Bool { true }
}

/// What a first launch starts with, what setup remembers, and the login switch at its end.
extension VerifySetupAndMenu {
    static func verifyRegularUndoInPractice(_ checks: Checks) {
        let snap = SetupSnap()
        let start = Date()
        snap.listeningSince = start
        let right = event(CGRect(x: 500, y: 0, width: 500, height: 800))
        snap.record(right, of: 1, receipt: MoveReceipt(moved: true, undoMarker: 7), began: start)
        snap.recordUndo(marker: 8, restored: [1], began: start)
        snap.recordUndo(marker: 7, restored: [2], began: start)
        snap.recordUndo(marker: 7, restored: [1], began: start.addingTimeInterval(-1))
        checks.expect(snap.phase == .worked(position: "is on the right") && snap.canUndo,
                      "Undo of another move, another window or an earlier command doesn’t finish practice")
        snap.recordUndo(marker: 7, restored: [1], began: start)
        checks.expect(snap.phase == .undone && !snap.canUndo, "The regular Undo command completes practice for the exact move")
    }

    static func verifyStartingSettings(_ checks: Checks, in work: URL) async throws {
        /// One launch: what it starts with, given the preferences it found.
        func launch(_ file: URL, _ defaults: MemoryDefaults, traces: [String: Any] = [:]) async -> TesseraSettings {
            let store = SettingsStore(fileURL: file)
            let ranBefore = AppDelegate.hasRunBefore(defaults.values.merging(traces) { $1 })
            return await AppDelegate.startingSettings(await store.load(), ranBefore: ranBefore, store: store, progress: SetupProgress(defaults: defaults))
        }
        func file(_ name: String = UUID().uuidString) -> URL { work.appendingPathComponent(name).appendingPathComponent("settings.json") }
        let icon = ["NSStatusItem VisibleCC TesseraStatusItem": 1]

        let new = file(), fresh = await launch(new, MemoryDefaults())
        checks.expect(fresh == .newInstall && fresh.tidyChoice == .onlyWhenAsked, "A new install rearranges nothing by itself")
        checks.expect(await SettingsStore(fileURL: new).load().settings == fresh, "That is saved at once, so closing setup early keeps it")

        let reinstalled = MemoryDefaults(), progress = SetupProgress(defaults: reinstalled), kept = file()
        _ = await launch(kept, reinstalled)
        checks.expect(progress.launchStep(triggerWorks: true, accessibilityMissing: false) == 0,
                      "A new install opens setup even when Accessibility already works")
        checks.expect(progress.launchStep(triggerWorks: false, accessibilityMissing: false) == 0, "And when its trigger is broken")
        progress.windowClosed()
        _ = await launch(kept, reinstalled)
        checks.expect(progress.launchStep(triggerWorks: true, accessibilityMissing: false) == nil && progress.unfinishedStep == 0,
                      "Once closed, it waits in the menu instead of opening at the next launch")
        checks.expect(progress.launchStep(triggerWorks: false, accessibilityMissing: true) == 0, "Without permission it always opens")

        // The first save fails, setup gets as far as the move page, and Tessera is launched again.
        let refused = file(), folder = refused.deletingLastPathComponent(), defaults = MemoryDefaults()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o555])
        let first = await launch(refused, defaults)
        checks.expect(first == .newInstall && !FileManager.default.fileExists(atPath: refused.path), "A first save that fails still starts quietly")
        SetupProgress(defaults: defaults).moved(to: 2)
        checks.expect(AppDelegate.hasRunBefore(defaults.values), "Setup leaves the same trace an earlier Tessera did")
        checks.expect(await launch(refused, defaults, traces: icon) == .newInstall, "After a failed first save, the next launch is still unanswered")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        checks.expect(await launch(refused, defaults, traces: icon) == .newInstall, "And the one after")
        checks.expect(await SettingsStore(fileURL: refused).load().settings == .newInstall, "Each launch tries the save again")
        try Data("not json".utf8).write(to: refused)
        checks.expect(await launch(refused, defaults, traces: icon) == .newInstall, "A new install whose file is damaged goes back to waiting")

        let untouched = file(), before = MemoryDefaults()
        for _ in 1...2 {
            let earlier = await launch(untouched, before, traces: icon)
            checks.expect(earlier == .defaults && earlier.menuBarItems.shortcuts && earlier.menuBarItems.checkForUpdates,
                          "Someone who never changed a setting keeps their behaviour and their menu")
        }
        checks.expect(!FileManager.default.fileExists(atPath: untouched.path) && SetupProgress(defaults: before).unfinishedStep == nil
                          && SetupProgress(defaults: before).launchStep(triggerWorks: true, accessibilityMissing: false) == nil,
                      "Nothing is written for them, and setup they finished stays finished")
        let midway = MemoryDefaults()
        midway.values["onboardingStep"] = 1
        checks.expect(await launch(file(), midway) == .defaults && SetupProgress(defaults: midway).unfinishedStep == 1,
                      "Setup an earlier Tessera left open can still be finished")
        var mix = TesseraSettings.defaults
        mix.splitFillsClosedGap = false
        for saved in [mix, .defaults] {
            let kept = file()
            try await SettingsStore(fileURL: kept).save(saved)
            checks.expect(await launch(kept, MemoryDefaults()) == saved, "Saved settings are kept exactly")
        }
        checks.expect(!AppDelegate.hasRunBefore([:]) && !AppDelegate.hasRunBefore(["AppleLanguages": 1]), "A clean Mac counts as new")
        for key in ["SULastCheckTime", "NSStatusItem VisibleCC TesseraStatusItem", "NSWindow Frame TesseraSettings", "onboardingStep"] {
            checks.expect(AppDelegate.hasRunBefore([key: 1]), "\(key) shows an earlier Tessera")
        }
    }

    /// Setup closed on each page, then reached again from the menu. The windows are never shown.
    static func verifyFinishSetup(_ checks: Checks) throws {
        let access = TriggerAccess.shared, original = access.state
        defer { access.state = original }
        access.state = .working
        let defaults = MemoryDefaults()
        checks.expect(SetupProgress(defaults: defaults).isNewInstall(foundNoFile: true, ranBefore: false), "A clean Mac is a new install")
        func menu(granted: Bool = true) -> MenuFixture {
            let fixture = MenuFixture(.newInstall, granted: granted, unfinished: SetupProgress(defaults: defaults).unfinishedStep)
            fixture.open()
            return fixture
        }
        for (index, page) in OnboardingView.Step.allCases.enumerated() {
            let step = page.rawValue
            var closed = 0
            let window = setupWindow(at: step, defaults) { closed += 1 }
            press("\u{1b}", 53, in: window)
            SetupProgress(defaults: defaults).windowClosed()
            window.close()
            let fixture = menu()
            checks.expect(closed == 1 && fixture.shown.contains("Finish Setup…") && fixture.menu.setupStep == step
                              && SetupProgress(defaults: defaults).openStep == nil,
                          "Setup closed on page \(index + 1) can be finished from the menu, on that page")
        }
        let practice = setupWindow(at: OnboardingView.Step.practice.rawValue, defaults) {}
        press("\u{0d}", 36, in: practice)
        checks.expect(SetupProgress(defaults: defaults).openStep == OnboardingView.Step.practice.rawValue,
                      "Return doesn’t silently skip practice before a window moves")
        practice.close()
        checks.expect(menu(granted: false).menu.setupStep == OnboardingView.accessibilityStep, "Permission lost later opens where that is fixed")
        for step in 0...OnboardingView.accessibilityStep {
            let waiting = MenuFixture(.newInstall, granted: false, unfinished: step).menu!
            checks.expect(waiting.setupStep == step, "Closed on page \(step + 1) before permission was given, it opens there again")
            waiting.accessibilityGranted = true
            waiting.accessibilityGranted = false
            checks.expect(waiting.setupStep == OnboardingView.accessibilityStep, "Permission that worked and then stopped opens where that is fixed")
            waiting.tapFailed = true
            checks.expect(waiting.setupStep == OnboardingView.accessibilityStep, "A broken trigger opens where that is fixed")
        }
        var closed = 0
        let last = setupWindow(at: OnboardingView.Step.ready.rawValue, defaults) { closed += 1 }
        press("\r", 36, in: last)
        last.close()
        checks.expect(closed == 1 && !menu().shown.contains("Finish Setup…"), "Done finishes setup for good")
        checks.expect(OnboardingView.Step(resuming: 3) == .ready && OnboardingView.Step(resuming: 2) == .practice,
                      "An older tiling-choice page resumes at Done, and an unfinished snap resumes at practice")
        let again = setupWindow(at: OnboardingView.accessibilityStep, defaults) {}
        again.close()
        checks.expect(!menu().shown.contains("Finish Setup…"), "Fixing permission later doesn’t bring it back")
    }

    private static func setupWindow(at step: Int, _ defaults: MemoryDefaults, onClose: @escaping () -> Void) -> NSWindow {
        let snap = SetupSnap()
        snap.lookForWindow = { true }
        let window = NSWindow(contentViewController: NSHostingController(rootView: OnboardingView(
            startStep: step, model: SettingsModel(settings: .newInstall), snap: snap, progress: SetupProgress(defaults: defaults), onClose: onClose)))
        window.isReleasedWhenClosed = false
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        return window
    }

    private static func press(_ key: String, _ code: UInt16, in window: NSWindow) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                           context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code) else { return }
        _ = window.performKeyEquivalent(with: event)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }

    static func verifyLogin(_ checks: Checks) async {
        let model = SettingsModel(), login = LoginItem()
        /// The switch is moved, then the view reads the status whenever a new read is asked for.
        func set(_ on: Bool, refused: Bool, really status: SMAppService.Status) async {
            login.change = { _ in if refused { throw CocoaError(.fileNoSuchFile) } }
            login.readStatus = { status }
            let asked = login.statusRequest
            login.set(on, in: model)
            if login.statusRequest != asked { await login.refresh(model) }
        }
        await set(true, refused: true, really: .notRegistered)
        checks.expect(!model.settings.launchAtLogin && login.error != nil, "A login item macOS refused stays off and says why")
        await set(true, refused: true, really: .requiresApproval)
        checks.expect(model.settings.launchAtLogin && login.error == nil && login.needsApproval,
                      "One that took in spite of an error shows as on, asking only for approval")
        await set(false, refused: true, really: .enabled)
        checks.expect(model.settings.launchAtLogin && login.error != nil && !login.needsApproval, "One that couldn’t be removed stays on and says why")
        await set(false, refused: false, really: .notRegistered)
        checks.expect(!model.settings.launchAtLogin && login.error == nil, "One macOS accepted follows the switch")
        await set(true, refused: false, really: .enabled)
        checks.expect(model.settings.launchAtLogin && login.error == nil, "Both ways")
    }
}
