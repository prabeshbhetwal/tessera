import AppKit
import os
import TesseraCore

/// Accessibility and the event tap: `TriggerAccess` and the menu bar are only ever told what happened here.
extension AppDelegate {
    func observePermission(trusted: Bool) {
        let observer = Permissions.observeAccessibility { [weak self] in self?.permissionChanged($0) }
        permissionObserver = observer
        Permissions.syncAccessibilityTrust(trusted, for: observer)
        TriggerAccess.shared.recheck = { [weak self] in self?.recheckAccessibility() }
    }

    func setTriggerAccess(_ state: TriggerAccess.State) {
        if TriggerAccess.shared.state != state { TriggerAccess.shared.state = state }
        statusItem?.accessibilityGranted = state == .working
        statusItem?.tapFailed = state == .broken
    }

    /// Coming back to Tessera catches a change macOS didn't announce, and tries a refused event tap again.
    func recheckAccessibility() {
        guard let lastAccessibilityGranted else { return }
        let trusted = Permissions.isAccessibilityTrusted
        if trusted != lastAccessibilityGranted || (trusted && TriggerAccess.shared.state == .broken) {
            permissionChanged(trusted)
        }
    }

    func permissionChanged(_ granted: Bool) {
        if let permissionObserver {
            Permissions.syncAccessibilityTrust(granted, for: permissionObserver)
        }
        if !granted, lastAccessibilityGranted == false { return }
        lastAccessibilityGranted = granted
        if granted {
            if coordinator?.start() == false { tapFailed() } else { tapWorks() }
        } else {
            tapFailing = false
            setTriggerAccess(.missing)
            coordinator?.stop()
            helpCenter?.interrupt()
            if let presenter = coordinator?.presenter, !presenter.isSettingsVisible {
                presenter.showOnboarding(startStep: OnboardingView.accessibilityStep, activate: false)
            }
        }
    }

    /// Accessibility reads as granted but macOS refused the event tap. The known cause is a stale Accessibility entry
    /// from an older (differently signed) build.
    func tapFailed() {
        log.error("Accessibility is granted but the event tap could not be created; stale permission entry?")
        if let permissionObserver {
            Permissions.syncAccessibilityTrust(nil, for: permissionObserver)
        }
        setTriggerAccess(.broken)
        // Every Accessibility change notification lands here while the failure lasts: alert once per streak.
        guard !tapFailing else { return }
        tapFailing = true
        Diagnostics.report(.triggerBlocked)
        Task { @MainActor [weak self] in
            guard let self, self.tapFailing else { return }
            let alert = NSAlert()
            alert.messageText = "Tessera can’t read the trigger"
            alert.informativeText = "Accessibility is allowed, but macOS won’t let Tessera watch the keyboard and mouse. "
                + "macOS may need this permission refreshed after an update. Tessera can reset it, then ask you to allow it again."
            alert.addButton(withTitle: "Fix Permission")
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "Not Now")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                // Setup's Accessibility step says what to do by hand.
                if await !TriggerAccess.shared.repair() {
                    self.coordinator?.presenter.showOnboarding(startStep: OnboardingView.accessibilityStep)
                }
            case .alertSecondButtonReturn: Permissions.openPrivacyPane("Privacy_Accessibility")
            default: break
            }
        }
    }

    func tapWorks() {
        tapFailing = false
        setTriggerAccess(.working)
    }
}
