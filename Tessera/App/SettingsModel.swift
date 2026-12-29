import AppKit
import Observation
import ServiceManagement
import TesseraCore

/// Observable wrapper the UI binds to. The coordinator persists and applies every change via `onChange`.
@MainActor @Observable
final class SettingsModel {
    /// Writes of an unchanged value are dropped before Observation sees them, so a binding that
    /// re-writes the same value can never trigger a re-render (and so never a render loop).
    var settings: TesseraSettings {
        get {
            access(keyPath: \.settings)
            return storage
        }
        set {
            guard !isReplacingSettings else { return }
            update(newValue)
        }
    }

    /// Pause Automatic Tiling. Never saved: it ends when Tessera quits. `SplitWatchers.setPaused` owns it; the menu and
    /// Settings ask through `setTilingPaused`.
    var isTilingPaused = false
    @ObservationIgnored var setTilingPaused: ((Bool) -> Void)?

    /// What Restore My Desk remembers. `DeskRecorder` owns it and its file; it is never part of the settings.
    var deskMemory = DeskMemory(session: "")
    /// The desk Restore My Desk went to last. Read it with `restoredDesk(_:)`, which knows when it no longer counts.
    @ObservationIgnored var restoredDesk: RestoredDesk?
    /// The file is there, whether or not Tessera could read it.
    var hasDeskFile = false
    /// Deletes the file and what it held. Returns why it couldn't, or nil once the file is gone.
    @ObservationIgnored var forgetDesks: (() async -> String?)?

    /// The Mac's Reduce Motion setting. Checks give their own, so they come out the same on every Mac.
    @ObservationIgnored var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    var saveError: String?
    /// Starting or finishing a replacement drops any Login Items read begun before it, even when the replacement
    /// keeps the same Boolean.
    var isReplacingSettings = false {
        didSet { loginStatusReads &+= 1 }
    }
    @ObservationIgnored var retrySave: (() -> Void)?
    @ObservationIgnored var importSettings: ((URL, Bool) async throws -> [String])?
    @ObservationIgnored var inspectImport: ((URL, Bool) async throws -> SettingsStore.ReviewedImport)?
    @ObservationIgnored var applyReviewedImport: ((SettingsStore.ReviewedImport) async throws -> [String])?
    @ObservationIgnored var exportSettings: ((URL) async throws -> Void)?
    @ObservationIgnored var onPointThresholdRaised: ((Double) -> Void)?

    var pointing: Bool {
        get { settings.ring.pointing }
        set {
            var next = settings
            next.ring.setPointing(newValue)
            let raised = next.ring.flickDistance > settings.ring.flickDistance
            settings = next
            if raised, settings == next { onPointThresholdRaised?(next.ring.flickDistance) }
        }
    }

    @ObservationIgnored private var storage: TesseraSettings
    @ObservationIgnored var onChange: (@MainActor (TesseraSettings) -> Void)?
    /// True while a slider is dragged: changes apply live and are saved once the drag ends.
    @ObservationIgnored var isAdjusting = false {
        didSet { if oldValue, !isAdjusting { onAdjustmentEnded?() } }
    }
    @ObservationIgnored var onAdjustmentEnded: (() -> Void)?

    init(settings: TesseraSettings = .defaults) {
        storage = settings
    }

    static func currentLoginItemPreference(fallback: Bool, status: SMAppService.Status = SMAppService.mainApp.status) -> Bool {
        switch status {
        case .enabled, .requiresApproval: true
        case .notRegistered: false
        default: fallback
        }
    }

    /// Reads `SMAppService.mainApp.status` off the main actor so startup never blocks on Login Items XPC.
    nonisolated static func readLoginItemStatus() -> SMAppService.Status {
        SMAppService.mainApp.status
    }

    @ObservationIgnored private var loginStatusReads = 0

    /// Reads the Login Items status off the main actor and applies it through `syncLaunchAtLogin`. Nil when the
    /// answer went stale on the way: a newer read, an edit to Launch at login, a settings replacement or
    /// `invalidateLoginStatus` happened, or the caller was cancelled. Every read that applies to the model comes
    /// through here. `expectedInitial` is the value the status may replace (startup passes the loaded value);
    /// `read` stands in for `SMAppService` in checks.
    func refreshLoginStatus(
        expectedInitial: Bool? = nil,
        read: @Sendable () async -> SMAppService.Status = {
            await Task.detached(priority: .userInitiated) { SettingsModel.readLoginItemStatus() }.value
        }
    ) async -> SMAppService.Status? {
        loginStatusReads &+= 1
        let mine = loginStatusReads, expected = expectedInitial ?? storage.launchAtLogin
        let status = await read()
        guard !Task.isCancelled, mine == loginStatusReads else { return nil }
        syncLaunchAtLogin(status: status, expectedInitial: expected)
        return status
    }

    /// Discards any Login Items read still in flight, for when the person changes the setting themselves.
    func invalidateLoginStatus() { loginStatusReads &+= 1 }

    /// Refreshes `launchAtLogin` from an asynchronous `SMAppService` status check without triggering a disk save.
    private func syncLaunchAtLogin(status: SMAppService.Status, expectedInitial: Bool) {
        guard !isReplacingSettings, storage.launchAtLogin == expectedInitial else { return }
        let resolved = Self.currentLoginItemPreference(fallback: expectedInitial, status: status)
        guard resolved != storage.launchAtLogin else { return }
        withMutation(keyPath: \.settings) { storage.launchAtLogin = resolved }
    }

    /// True while Tessera writes a split it learned or used, which changes no layout (see `configurationChanged`).
    @ObservationIgnored private(set) var isLearningSplits = false

    func learn(_ splits: [LearnedSplit]) {
        isLearningSplits = true
        defer { isLearningSplits = false }
        settings.learnedSplits = splits
    }

    func applyImportedSettings(_ settings: TesseraSettings) {
        update(settings)
    }

    private func update(_ settings: TesseraSettings) {
        guard settings != storage else { return }
        if settings.launchAtLogin != storage.launchAtLogin { loginStatusReads &+= 1 }
        withMutation(keyPath: \.settings) { storage = settings }
        onChange?(settings)
    }
}
