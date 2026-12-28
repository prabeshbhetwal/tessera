import AppKit

/// Reports when macOS takes away what a tip points at: a Space switch, sleep, a switch to another user, or the tip's
/// display being unplugged or rearranged. Says nothing while no tip is showing.
@MainActor
final class HelpInterruptions: NSObject {
    /// The frame of the display the tip is on; nil while none is showing.
    var displayFrame: CGRect? {
        didSet { display = displayFrame.flatMap { frame in screens().first { $0.value == frame }?.key } }
    }
    /// Which display that is: another one can move into its frame when it goes.
    private var display: CGDirectDisplayID?
    private let screens: @MainActor () -> [CGDirectDisplayID: CGRect]
    private let onInterrupt: () -> Void

    init(workspace: NotificationCenter = NSWorkspace.shared.notificationCenter, app: NotificationCenter = .default,
         screens: @escaping @MainActor () -> [CGDirectDisplayID: CGRect] = HelpInterruptions.connectedScreens,
         onInterrupt: @escaping () -> Void) {
        self.screens = screens
        self.onInterrupt = onInterrupt
        super.init()
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(interrupted), name: name, object: nil)
        }
        app.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification,
                        object: nil)
    }

    @objc private func interrupted() {
        if displayFrame != nil { onInterrupt() }
    }

    @objc private func screensChanged() {
        if let displayFrame, display.flatMap({ screens()[$0] }) != displayFrame { onInterrupt() }
    }

    private static func connectedScreens() -> [CGDirectDisplayID: CGRect] {
        Dictionary(NSScreen.screens.compactMap { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { ($0.uint32Value, screen.frame) }
        }, uniquingKeysWith: { first, _ in first })
    }
}
