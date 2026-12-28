import AppKit
import TesseraCore

extension QuitFixture {
    func editAndRelease() {
        guard let coordinator = delegate.coordinator else { finish(false, "missing coordinator"); return }
        var newer = delegate.model.settings
        newer.hudSeconds = 7
        delegate.model.settings = newer
        coordinator.scheduleSave(newer)
        held.release.signal()
        NSFileCoordinator.removeFilePresenter(held)
    }

    func verifyTermination() {
        switch mode {
        case "newest":
            let saved = try? SettingsStore.decode(Data(contentsOf: file)).settings
            finish(saved?.hudSeconds == 7 && !sawChoice && ContinuousClock.now - clock < .seconds(2),
                   "quit saved the newest edit within the original deadline")
        case "logout-during":
            finish(receivedEarlyLogout && !sawChoice && ContinuousClock.now - clock < .seconds(3),
                   "system quit reached the actual delegate before the manual save expired")
        case "saved-later":
            let saved = try? SettingsStore.decode(Data(contentsOf: file)).settings
            finish(sawChoice && Self.keepButtons.isEmpty && saved?.hudSeconds == 7,
                   "the late save finished the original quit after dismissing the alert")
        default:
            finish(false, "a background save quit on the user's behalf")
        }
    }

    func verifyQuitAtSaveBoundary() {
        let timeout = SettingsQuitSave.Outcome.timedOut
        let savedAtDeadline = timeout.resolving(pending: false, importFailed: false)
        let stillSaving = timeout.resolving(pending: true, importFailed: false)
        let failedImport = timeout.resolving(pending: false, importFailed: true)
        let newerEdit = SettingsQuitSave.Outcome.saved.resolving(pending: true, importFailed: false)
        finish(savedAtDeadline == .saved && stillSaving == .timedOut && newerEdit == .timedOut && failedImport == .importFailed,
               "deadline uses the current save state without swallowing an import failure")
    }

    func verifyImportWithPendingEdit(_ coordinator: Coordinator) async throws {
        var edited = delegate.model.settings
        edited.hudSeconds = 5
        delegate.model.isAdjusting = true
        coordinator.scheduleSave(edited)
        let cancel = mode == "cancel-import"
        coordinator.importTask = Task {
            if cancel { try await Task.sleep(for: .seconds(5)) }
            throw CocoaError(.fileWriteNoPermission)
        }
        if cancel { coordinator.importTask?.cancel() }
        let outcome = await coordinator.flushSave()
        let saved = try SettingsStore.decode(Data(contentsOf: file)).settings
        finish(outcome == .importFailed && saved.hudSeconds == 5,
               "quit persisted the pending edit and reported the import failure")
    }

    func verifyPresentedChoice(_ button: NSButton) {
        guard let window = button.window else { finish(false, "the quit choice has no window"); return }
        if mode == "centre" {
            let cursor = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(cursor) } ?? NSScreen.main
            guard let frame = screen?.visibleFrame else { finish(false, "no active screen"); return }
            finish(abs(window.frame.midX - frame.midX) <= 1 && abs(window.frame.midY - frame.midY) <= 1,
                   "the quit choice was centred on the active screen")
        } else if mode == "saved-later" {
            editAndRelease()
        } else if mode == "floating-settings" {
            guard let settings = NSApp.windows.first(where: { $0.title == "Tessera Settings" && $0.isVisible }) else {
                finish(false, "the floating Settings window did not open")
                return
            }
            settings.setFrameOrigin(NSPoint(x: window.frame.midX - settings.frame.width / 2,
                                            y: window.frame.midY - settings.frame.height / 2))
            settings.orderFrontRegardless()
            Task {
                let inFront = await eventually {
                    let stacking = Self.windowStack(at: window.frame)
                    guard let alertIndex = Self.alertIndex(window, in: stacking),
                          let settingsIndex = stacking.firstIndex(where: { $0.number == settings.windowNumber }) else { return false }
                    return alertIndex < settingsIndex
                }
                finish(settings.level == .floating && settings.frame.contains(window.frame) && inFront,
                       "the quit alert stayed above the overlapping floating Settings window")
            }
        } else if mode == "active-space" {
            let reply = delegate.applicationShouldTerminate(NSApp)
            let behavior = window.collectionBehavior
            finish(reply == .terminateCancel && Self.keepButtons.first?.window === window
                   && behavior.contains([.moveToActiveSpace, .canJoinAllApplications]),
                   "repeat Quit raised the same alert with active-Space and cross-app full-screen behavior")
        } else {
            Task { await verifyCoveredChoice(window) }
        }
    }

    private func verifyCoveredChoice(_ window: NSWindow) async {
        let folder = file.deletingLastPathComponent()
        let yieldRequest = folder.appendingPathComponent("yield-request")
        let yieldReady = folder.appendingPathComponent("yield-ready")
        func cover(at level: Int) -> Process {
            let peer = Process()
            peer.executableURL = URL(fileURLWithPath: CommandLine.arguments[3])
            peer.arguments = ["cover", NSStringFromRect(window.frame.insetBy(dx: -12, dy: -12)),
                              String(level), String(ProcessInfo.processInfo.processIdentifier), folder.path]
            return peer
        }
        let peer = cover(at: window.level.rawValue), third = cover(at: window.level.rawValue + 1)
        func finishCover(_ passed: Bool, _ message: String) {
            for process in [peer, third] where process.isRunning { process.terminate() }
            finish(passed, message)
        }
        do { try peer.run() }
        catch { finish(false, "could not run the separate covering application: \(error)"); return }
        let peerPID = peer.processIdentifier
        guard await eventually({ Self.isCovered(window, by: peerPID) }) else {
            finishCover(false, "the other application's window did not cover the alert (\(Self.describeStack(window)))")
            return
        }
        // Whether macOS lets an app come forward here at all: with nobody at the Mac it can refuse. Settled before the
        // repeat Quit, so an alert that should have taken the keyboard and didn't still fails.
        let peerActive = await eventually { NSRunningApplication(processIdentifier: peerPID)?.isActive == true }
        let activationWorks = peerActive || NSApp.isActive
        do { try Data().write(to: yieldRequest) }
        catch { finishCover(false, "could not request the activation hand-off"); return }
        guard await eventually({ FileManager.default.fileExists(atPath: yieldReady.path) }) else {
            finishCover(false, "the covering app didn't offer activation")
            return
        }
        RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        let raised = await eventually {
            Self.isOnlyChoice(window) && Self.windowStack(at: window.frame).contains { $0.owner == peerPID }
                && Self.topWindow(over: window) == window.windowNumber
                && (!activationWorks || NSApp.isActive && NSApp.keyWindow === window)
        }
        guard raised else {
            let focus = "active \(NSApp.isActive), key \(NSApp.keyWindow === window), activation works \(activationWorks)"
            finishCover(false, "repeat Quit did not raise the same alert over the other application's window (\(focus), \(Self.describeStack(window)))")
            return
        }
        // The check itself: a third app's window over the raised alert has to count as covering it.
        do { try third.run() }
        catch { finishCover(false, "could not run the third application: \(error)"); return }
        guard await eventually({ Self.isCovered(window, by: third.processIdentifier) }) else {
            finishCover(false, "a third application's window over the open alert went unnoticed (\(Self.describeStack(window)))")
            return
        }
        if !activationWorks {
            print("NOTE front: keyboard focus wasn't checked, because macOS didn't let an app come forward in this session")
            fflush(stdout)
        }
        finishCover(true, "repeat Quit raised the same alert over the other application's window"
                        + (activationWorks ? " and gave it the keyboard" : ""))
    }

    /// The first window at the alert's centre, whichever app it belongs to. The window list can't say whether that is
    /// the alert: on macOS 27 a second window, with its own number, draws it.
    private static func topWindow(over window: NSWindow) -> Int {
        NSWindow.windowNumber(at: NSPoint(x: window.frame.midX, y: window.frame.midY), belowWindowWithWindowNumber: 0)
    }

    private static func isOnlyChoice(_ window: NSWindow) -> Bool {
        window.isVisible && keepButtons.count == 1 && keepButtons.first?.window === window
    }

    /// Whether the alert is still open, with that application's window in front of all of it.
    private static func isCovered(_ window: NSWindow, by owner: pid_t) -> Bool {
        let stacking = windowStack(at: window.frame)
        guard isOnlyChoice(window), let alertIndex = alertIndex(window, in: stacking),
              let coverIndex = stacking.firstIndex(where: { $0.owner == owner }) else { return false }
        return coverIndex < alertIndex && stacking[coverIndex].bounds.contains(windowServerRect(window.frame))
            && topWindow(over: window) == stacking[coverIndex].number
    }

    private static func describeStack(_ window: NSWindow) -> String {
        let windows = windowStack(at: window.frame).map { "\($0.number) of \($0.owner) at level \($0.layer) \($0.bounds)" }
        let alert = "alert \(window.windowNumber) of \(ProcessInfo.processInfo.processIdentifier) \(windowServerRect(window.frame))"
        return "\(alert), first at its centre \(topWindow(over: window)), front to back: \(windows.joined(separator: "; "))"
    }

    private func eventually(_ check: () -> Bool) async -> Bool {
        let end = ContinuousClock.now + .seconds(2)
        while .now < end {
            if check() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return false
    }

    private struct LayeredWindow {
        let number: Int
        let owner: pid_t
        let layer: Int
        let bounds: CGRect
    }

    private static func windowStack(at frame: CGRect) -> [LayeredWindow] {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let target = windowServerRect(frame), point = CGPoint(x: target.midX, y: target.midY)
        return windows.compactMap { info in
            guard let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), rect.contains(point),
                  let number = info[kCGWindowNumber as String] as? Int,
                  let owner = info[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = info[kCGWindowLayer as String] as? Int else { return nil }
            return LayeredWindow(number: number, owner: owner, layer: layer, bounds: rect)
        }
    }

    /// AppKit measures up from the bottom of the first screen, WindowServer down from its top. An alert's own
    /// WindowServer bounds can't stand in for its frame: they can include a wide margin around it.
    private static func windowServerRect(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - frame.maxY, width: frame.width, height: frame.height)
    }

    private static func alertIndex(_ window: NSWindow, in stacking: [LayeredWindow]) -> Int? {
        // AppKit can composite the alert panel under a different WindowServer ID.
        let pid = ProcessInfo.processInfo.processIdentifier
        return stacking.firstIndex { $0.owner == pid && $0.layer == window.level.rawValue }
    }

    static func runCover() {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let window = NSWindow(contentRect: NSRectFromString(CommandLine.arguments[2]),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: Int(CommandLine.arguments[3]) ?? 0)
        window.animationBehavior = .none
        app.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        let folder = URL(fileURLWithPath: CommandLine.arguments[5])
        let request = folder.appendingPathComponent("yield-request")
        let ready = folder.appendingPathComponent("yield-ready")
        if let target = Int32(CommandLine.arguments[4]).flatMap({ NSRunningApplication(processIdentifier: $0) }) {
            Task {
                while !FileManager.default.fileExists(atPath: request.path) { try? await Task.sleep(for: .milliseconds(25)) }
                // The test runner supplies the cooperative hand-off normally allowed by a user selection.
                app.yieldActivation(to: target)
                try? Data().write(to: ready)
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20) { exit(0) }
        withExtendedLifetime(window) { app.run() }
    }
}
