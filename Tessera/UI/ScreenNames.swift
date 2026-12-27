import AppKit
import Observation
import TesseraCore

/// Screen names and frames for Settings, read from AppKit only when the screens or the qualified display families
/// change, never while SwiftUI builds a view. Views reading it observe `revision`, so an open pane's display pickers,
/// summaries and search results follow a display being connected, disconnected or renamed.
@MainActor
@Observable
final class ScreenNames {
    struct Screen: Equatable {
        let name: String
        let frame: CGRect
    }

    /// What Settings knows about the connected displays.
    struct Snapshot {
        var screens: [Screen] = []
        /// Connected displays laid out with default settings, by name: enough to identify and pick one.
        var connected: [(name: String, context: DisplayContext)] = []

        /// The screens AppKit reports now. Reads the WindowServer, so only `refresh` calls it.
        @MainActor static func current() -> Snapshot {
            Snapshot(screens: NSScreen.screens.map { Screen(name: $0.localizedName, frame: $0.frame) },
                     connected: DisplayService.connectedScreens(settings: .defaults).map { ($0.screen.localizedName, $0.context) })
        }
    }

    private static let shared = ScreenNames()

    /// Bumped on every refresh; part of any cache key built from display names.
    private(set) var revision = 0
    @ObservationIgnored private var snapshot: Snapshot?
    @ObservationIgnored private var observer: NSObjectProtocol?

    static var revision: Int { shared.revision }

    /// The name of the screen containing `display`'s visible centre, or "Display".
    static func name(of display: DisplayContext) -> String {
        let centre = CGPoint(x: display.visibleFrame.midX, y: display.visibleFrame.midY)
        return shared.current.screens.first { $0.frame.contains(centre) }?.name ?? "Display"
    }

    /// The name of the screen whose frame is exactly `frame`; nil when none is connected there.
    static func name(frame: CGRect) -> String? { shared.current.screens.first { $0.frame == frame }?.name }

    static var connected: [(name: String, context: DisplayContext)] { shared.current.connected }

    /// Reads the screens again and tells every observing view. Call when screens change or settings register new
    /// display families, which changes the connected displays' storage keys. `snapshot` stands in for AppKit in checks.
    static func refresh(_ snapshot: Snapshot? = nil) {
        // Observe before reading, so a change landing between the read and the first view isn't missed.
        shared.observeOnce()
        shared.snapshot = snapshot ?? .current()
        shared.revision &+= 1
    }

    /// Reading `revision` makes the caller observe the next refresh. The first read before any refresh fills the
    /// snapshot once; `WindowPresenter` refreshes before Settings first draws, so that path is a fallback.
    private var current: Snapshot {
        _ = revision
        observeOnce()
        if let snapshot { return snapshot }
        let first = Snapshot.current()
        snapshot = first
        return first
    }

    private func observeOnce() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { ScreenNames.refresh() }
        }
    }
}
