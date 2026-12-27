import AppKit
import TesseraCore

/// Screen names and frames for Settings, read from AppKit once and again only after the screens change, so
/// views never enumerate `NSScreen` while SwiftUI builds them.
@MainActor
enum ScreenNames {
    private struct Screen {
        let name: String
        let frame: CGRect
    }

    private static var cachedScreens: [Screen]?
    private static var cachedConnected: [(name: String, context: DisplayContext)]?
    private static var observer: NSObjectProtocol?

    /// The name of the screen containing `display`'s visible centre, or "Display".
    static func name(of display: DisplayContext) -> String {
        let centre = CGPoint(x: display.visibleFrame.midX, y: display.visibleFrame.midY)
        return screens.first { $0.frame.contains(centre) }?.name ?? "Display"
    }

    /// The name of the screen whose frame is exactly `frame`; nil when none is connected there.
    static func name(frame: CGRect) -> String? { screens.first { $0.frame == frame }?.name }

    /// Connected displays laid out with default settings, by name: enough to identify and pick one.
    static var connected: [(name: String, context: DisplayContext)] {
        observeOnce()
        if let cachedConnected { return cachedConnected }
        let connected = DisplayService.connectedScreens(settings: .defaults).map { ($0.screen.localizedName, $0.context) }
        cachedConnected = connected
        return connected
    }

    private static var screens: [Screen] {
        observeOnce()
        if let cachedScreens { return cachedScreens }
        let screens = NSScreen.screens.map { Screen(name: $0.localizedName, frame: $0.frame) }
        cachedScreens = screens
        return screens
    }

    private static func observeOnce() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { cachedScreens = nil; cachedConnected = nil }
        }
    }
}
