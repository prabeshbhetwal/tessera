import Combine
import Foundation
import os
import Sparkle
import TesseraCore

/// Applies the user's `UpdateSettings` to Sparkle and exposes what the UI needs: the manual check, whether one
/// can start, when the last one ran and whether a found update is waiting. One instance per process, reached as
/// `UpdateService.shared`. Sparkle starts on the first `apply(_:)`, so it never runs on stale defaults.
@MainActor
final class UpdateService: NSObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate,
    ObservableObject {
    static let shared = UpdateService()

    /// Mirrors `SPUUpdater.canCheckForUpdates` (KVO): false while a check or update session is running.
    @Published private(set) var canCheckForUpdates = false

    /// True while a scheduled check's update alert waits unseen (a menu bar app's alert can sit behind other
    /// windows). Cleared once the person gives the alert attention or the session ends.
    @Published private(set) var updateWaiting = false

    /// Cached off-body check: true when the app on disk differs from the build that launched.
    @Published private(set) var replacedSinceLaunch = false
    private(set) var isRelaunchingForUpdate = false

    /// Pass-through: Sparkle documents no KVO for it, so views re-render when `canCheckForUpdates` flips
    /// at the end of a check. Does not instantiate Sparkle before `apply(_:)` starts it.
    var lastUpdateCheckDate: Date? { controller?.updater.lastUpdateCheckDate }

    /// Called when the person changes "install automatically" in Sparkle's own update alert, so the
    /// settings stay the one source of truth. Set by the app delegate.
    var onInstallAutomaticallyChange: ((Bool) -> Void)?

    /// What `apply(_:)` last wrote; nil until the first call, which also creates and starts Sparkle.
    private var lastApplied: UpdateSettings?
    private static let log = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "updates")
    private var channels: Set<String> = []
    private var subscriptions: Set<AnyCancellable> = []
    /// Created lazily on the first `apply(_:)` so touching `UpdateService.shared` never blocks startup.
    private var controller: SPUStandardUpdaterController?

    private override init() {
        super.init()
    }

    private func ensureController() -> SPUStandardUpdaterController {
        if let controller { return controller }
        let controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: self, userDriverDelegate: self
        )
        self.controller = controller
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheckForUpdates)
        // The alert's checkbox writes Sparkle's own preference. Delivered on main, then read live, so a value
        // queued during `apply(_:)` and already superseded is never written back.
        updater.publisher(for: \.automaticallyDownloadsUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.installAutomaticallyChanged() }
            .store(in: &subscriptions)
        return controller
    }

    func apply(_ settings: UpdateSettings) {
        // Unrelated settings edits must not make Sparkle rewrite its preferences and reschedule its check.
        guard settings != lastApplied else { return }
        let starting = lastApplied == nil
        if starting { refreshReplacedStatus() }
        // Before the setters: their own change notifications are echoes of this value.
        lastApplied = settings
        let controller = ensureController()
        let updater = controller.updater
        updater.automaticallyChecksForUpdates = settings.checkAutomatically
        updater.updateCheckInterval = settings.interval.seconds
        updater.automaticallyDownloadsUpdates = settings.installAutomatically
        channels = settings.allowedChannels(
            runningVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        if starting { controller.startUpdater() }
    }

    func checkForUpdates() {
        controller?.updater.checkForUpdates()
    }

    private func installAutomaticallyChanged() {
        guard let updater = controller?.updater else { return }
        // Sparkle forces the value off while checks are off; that is not the person's choice.
        guard updater.automaticallyChecksForUpdates, let applied = lastApplied,
              updater.automaticallyDownloadsUpdates != applied.installAutomatically else { return }
        onInstallAutomaticallyChange?(updater.automaticallyDownloadsUpdates)
    }

    // SPUUpdaterDelegate is `NS_SWIFT_UI_ACTOR` (main-actor isolated), so no lock is needed.
    func allowedChannels(for updater: SPUUpdater) -> Set<String> { channels }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        isRelaunchingForUpdate = true
    }

    static let replacedMessage =
        "Tessera was replaced while it was open. Quit Tessera and open it again, then check for updates."

    /// Refreshes `replacedSinceLaunch` from disk. Call on Settings appearance/activation and before checks—never in `body`.
    func refreshReplacedStatus() {
        let onDisk = Self.bundleVersionOnDisk()
        let running = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let replaced = onDisk != nil && onDisk != running
        if replacedSinceLaunch != replaced { replacedSinceLaunch = replaced }
    }

    /// Refuses every check while `replacedSinceLaunch`: a manual check shows `replacedMessage`, a scheduled one
    /// fails silently and Settings › Updates says why.
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        refreshReplacedStatus()
        guard replacedSinceLaunch else { return }
        throw NSError(domain: "com.prabeshbhetwal.Tessera.updates", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: Self.replacedMessage])
    }

    /// Logs why an update cycle stopped; "no update found" and a cancelled authorisation are routine.
    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        isRelaunchingForUpdate = false
        let error = error as NSError
        let routine = error.domain == SUSparkleErrorDomain
            && [Int(SUError.noUpdateError.rawValue), Int(SUError.installationCanceledError.rawValue)].contains(error.code)
        if routine {
            Self.log.debug("update cycle ended: \(error.localizedDescription, privacy: .public)")
        } else {
            let detail = "\(error.domain) \(error.code): \(error.localizedDescription)"
            Self.log.error("update cycle aborted (\(detail, privacy: .public))")
            Diagnostics.report(.updateStopped, error)
        }
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        isRelaunchingForUpdate = false
    }

    /// Read from the file: `Bundle` keeps the Info.plist it loaded at launch for the life of the process.
    private static func bundleVersionOnDisk() -> String? {
        let plist = Bundle.main.bundleURL.appendingPathComponent("Contents/Info.plist")
        return NSDictionary(contentsOf: plist)?["CFBundleVersion"] as? String
    }

    // MARK: - SPUStandardUserDriverDelegate (called on the main thread; `@preconcurrency` checks it)

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        if !state.userInitiated { updateWaiting = true }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        updateWaiting = false
    }

    func standardUserDriverWillFinishUpdateSession() {
        updateWaiting = false
        isRelaunchingForUpdate = false
    }
}
