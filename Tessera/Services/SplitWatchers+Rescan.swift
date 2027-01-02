import AppKit
import TesseraCore

/// When the windows are read again: the regular check for windows that went without an event, and the re-arm after a
/// change. Both cost window-server and Accessibility calls, so neither does more than the moment needs.
extension SplitWatchers {
    /// What the regular check asks about the Mac; the native checks replace it.
    struct Attendance {
        /// Locked, or another user's session on screen: no window here can change by hand.
        var isAway: @MainActor () -> Bool
        /// Seconds since anyone last used the keyboard, mouse or trackpad.
        var idleSeconds: @MainActor () -> TimeInterval

        @MainActor static var live = Attendance(
            isAway: {
                guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
                return session["CGSSessionScreenIsLocked"] as? Bool == true
                    || session[kCGSessionOnConsoleKey as String] as? Bool == false
            },
            // The raw value is Core Graphics' "any input" event type, which has no Swift name.
            idleSeconds: { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) })
    }

    static let checkInterval: TimeInterval = 1, idleCheckInterval: TimeInterval = 10, idleAfter: TimeInterval = 30

    /// Every second while someone is using the Mac or a recovery is due, every ten once it is idle, never while it is
    /// locked. Windows that send their events are still handled at once.
    func ensureLifecycleTimer() {
        guard !attendance.isAway() else {
            lifecycleTimer?.invalidate()
            lifecycleTimer = nil
            return
        }
        let recovering = activeWorkspaceKeys.values.contains { key in
            guard let record = workspaceStore[key] else { return false }
            return record.obstructedClose != nil || (record.recoveryPending && record.recoveryRetries < Self.recoveryRetryLimit)
        }
        let interval = attendance.idleSeconds() < Self.idleAfter || recovering ? Self.checkInterval : Self.idleCheckInterval
        guard lifecycleTimer?.timeInterval != interval else { return }
        lifecycleTimer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.ensureLifecycleTimer()
                if self?.lifecycleTimer != nil { self?.checkMissingWindows() }
            }
        }
        timer.tolerance = interval / 4
        RunLoop.main.add(timer, forMode: .common)
        lifecycleTimer = timer
    }

    /// The timer stopped itself while the Mac was away. `armSoon` starts it again after any other change, too.
    func connectReturnNotifications() {
        let back: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.model.settings.learnSplits else { return }
                self.ensureLifecycleTimer()
                self.armSoon()
            }
        }
        let distributed = DistributedNotificationCenter.default()
        let workspace = NSWorkspace.shared.notificationCenter
        recordNotification(distributed.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main, using: back), on: distributed)
        recordNotification(workspace.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main, using: back), on: workspace)
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            recordNotification(workspace.addObserver(
                forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stopMouseWaits() }
            }, on: workspace)
        }
    }

    /// Background windows can be ⌘-dragged side by side without a focus change, so a display used since its last read is
    /// read again once that is this old.
    static let scanLimit: Duration = .seconds(10)

    func scanOverdue(_ display: String) -> Bool {
        guard let last = lastScans[display] else { return true }
        let age = ContinuousClock.now - last
        return age >= Self.scanLimit && age > .seconds(attendance.idleSeconds())
    }

    /// Re-reads every display after `delay` and watches the ones whose windows sit side by side.
    func armSoon(after delay: Duration = SplitWatcher.settle) {
        armsEveryDisplay = model.settings.learnSplits
        scheduleArm(after: delay)
    }

    /// The same after a focus change, which most likely followed a hand change on the display that had the focus or the
    /// one that has it now. Displays not read for a while come too, and a full re-read still to come stays full.
    func armFocusedSoon() { scheduleArm(after: SplitWatcher.settle) }

    private func scheduleArm(after delay: Duration) {
        onActivity?()
        pendingArm?.cancel()
        pendingArm = nil
        guard model.settings.learnSplits else { return }
        pendingArm = Task { [weak self] in
            await WindowMutationScope.$ticket.withValue(nil) {
                do { try await Task.sleep(for: delay) } catch { return }
                await self?.rescan()
            }
        }
    }

    private func rescan() async {
        arming += 1
        defer { arming -= 1 }
        guard model.settings.learnSplits, Permissions.isAccessibilityTrusted else { return }
        ensureLifecycleTimer()
        lifecycle.refresh()
        let (scope, focus) = await focusScope()
        for display in displays.displays {
            let key = display.id.storageKey
            guard armsEveryDisplay || scope?.contains(key) != false || scanOverdue(key) else { continue }
            await readAndArm(display)
            if !Task.isCancelled { lastScans[key] = .now }
        }
        recordOnScreenPresence()
        guard !Task.isCancelled else { return }
        armsEveryDisplay = false
        lastFocus = focus
    }

    /// The displays of the window with the focus and of the one that had it last, which may have been dragged since; nil
    /// for all of them, when either can't be told.
    private func focusScope() async -> (displays: Set<String>?, focus: (window: WindowRef, display: String)?) {
        guard displays.displays.count > 1 else { return (nil, nil) }
        func display(of window: WindowRef) async -> String? {
            await windows.frame(of: window).flatMap { displays.displays.display(at: CGPoint(x: $0.midX, y: $0.midY)) }?.id.storageKey
        }
        // No window has the focus (the desktop, or Tessera itself): the last one still counts.
        guard let window = await Self.focusedWindow(windows) else { return (lastFocus.map { [$0.display] }, lastFocus) }
        guard let now = await display(of: window) else { return (nil, lastFocus) }
        guard let last = lastFocus else { return (nil, (window, now)) }
        let moved = last.window == window ? now : await display(of: last.window)
        return (Set([now, last.display, moved].compactMap { $0 }), (window, now))
    }
}
