import CoreFoundation
import Observation
import TesseraCore

extension SystemTiling {
    /// Reads what macOS does with windows dragged to the edges. Apple documents the switches (System Settings › Desktop
    /// & Dock) but no way for an app to read them. These are the values System Settings stores; Tessera only ever reads
    /// them. One that was never changed isn't stored, and is on. Replaced by the native checks.
    @MainActor static var current: @Sendable () -> SystemTiling = {
        let domain = "com.apple.WindowManager" as CFString
        CFPreferencesAppSynchronize(domain)
        let isOn = { (key: String) in CFPreferencesCopyAppValue(key as CFString, domain) as? Bool ?? true }
        return SystemTiling(sides: isOn("EnableTilingByEdgeDrag"), top: isOn("EnableTopTilingByEdgeDrag"),
                            option: isOn("EnableTilingOptionAccelerator"))
    }
}

/// The last reading, for Settings to show beside Drag to snap, and to refresh when System Settings may have changed.
@MainActor @Observable
final class SystemTilingWatch {
    static let shared = SystemTilingWatch()
    private(set) var value = SystemTiling.off

    func refresh() async {
        let read = SystemTiling.current
        value = await Task.detached { read() }.value
    }
}
