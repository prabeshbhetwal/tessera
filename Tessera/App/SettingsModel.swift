import Foundation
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

    var saveError: String?
    var isReplacingSettings = false
    @ObservationIgnored var retrySave: (() -> Void)?
    @ObservationIgnored var importSettings: ((URL, Bool) async throws -> [String])?
    @ObservationIgnored var inspectImport: ((URL, Bool) async throws -> [String])?
    @ObservationIgnored var exportSettings: ((URL) async throws -> Void)?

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

    /// Refreshes `launchAtLogin` from an asynchronous `SMAppService` status check without triggering a disk save.
    func syncLaunchAtLogin(status: SMAppService.Status, expectedInitial: Bool) {
        guard !isReplacingSettings, storage.launchAtLogin == expectedInitial else { return }
        let resolved = Self.currentLoginItemPreference(fallback: expectedInitial, status: status)
        guard resolved != storage.launchAtLogin else { return }
        withMutation(keyPath: \.settings) { storage.launchAtLogin = resolved }
    }

    func applyImportedSettings(_ settings: TesseraSettings) {
        update(settings)
    }

    private func update(_ settings: TesseraSettings) {
        guard settings != storage else { return }
        withMutation(keyPath: \.settings) { storage = settings }
        onChange?(settings)
    }
}
