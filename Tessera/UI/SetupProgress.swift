import Foundation

/// What setup remembers between launches. Kept in the preferences, not the settings file, so a settings save that fails
/// can't lose it.
struct SetupProgress {
    var defaults = UserDefaults.standard

    /// Page of a setup whose window is still open, or that a new install is about to open, so a relaunch midway carries on
    /// there. Cleared when the window closes.
    private(set) var openStep: Int? {
        get { defaults.object(forKey: "onboardingStep") as? Int }
        nonmutating set { write(newValue, "onboardingStep") }
    }

    /// The page to go back to until setup is finished. Nil for people who finished, or who set Tessera up before this
    /// was kept: they are never asked again.
    private(set) var unfinishedStep: Int? {
        get { defaults.object(forKey: "setupUnfinishedStep") as? Int }
        nonmutating set { write(newValue, "setupUnfinishedStep") }
    }

    /// Whether this Mac was new to Tessera, decided once at the first launch that asks. Nothing written since, by this
    /// version or a later one, can change the answer.
    private var startedNew: Bool? { defaults.object(forKey: "startedAsNewInstall") as? Bool }

    /// Decides on the first call, from what was there before this launch; later calls repeat that answer.
    func isNewInstall(foundNoFile: Bool, ranBefore: Bool) -> Bool {
        if let startedNew { return startedNew }
        let new = foundNoFile && !ranBefore
        // Setup starts now, or an older version's was still open.
        unfinishedStep = new ? 0 : openStep
        if new { openStep = 0 }
        defaults.set(new, forKey: "startedAsNewInstall")
        // A crash straight after must not lose it.
        defaults.synchronize()
        return new
    }

    /// Where setup opens by itself at launch, if it does: one still open (macOS relaunches Tessera to grant permission)
    /// carries on, but not past Accessibility until the trigger works. Without permission it always opens.
    @MainActor func launchStep(triggerWorks: Bool, accessibilityMissing: Bool) -> Int? {
        guard let step = openStep ?? (accessibilityMissing ? 0 : nil) else { return nil }
        return triggerWorks ? step : min(step, OnboardingView.accessibilityStep)
    }

    func moved(to step: Int) {
        openStep = step
        if unfinishedStep != nil { unfinishedStep = step }
    }

    /// Closed early or finished: it no longer opens by itself, and `unfinishedStep` says which.
    func windowClosed() { openStep = nil }

    func finish() { unfinishedStep = nil }

    private func write(_ value: Int?, _ key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}
