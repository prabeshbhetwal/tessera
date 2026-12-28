import AppKit

/// Reports when macOS takes away what a tip points at: a Space switch, sleep, a switch to another user, or the tip's
/// display being unplugged or rearranged. Says nothing while no tip is showing.
@MainActor
final class HelpInterruptions: NSObject {
    /// The frame of the display the tip is on; nil while none is showing.
    var displayFrame: CGRect?
    private let screens: () -> [CGRect]
    private let onInterrupt: () -> Void

    init(workspace: NotificationCenter = NSWorkspace.shared.notificationCenter, app: NotificationCenter = .default,
         screens: @escaping () -> [CGRect] = { NSScreen.screens.map(\.frame) }, onInterrupt: @escaping () -> Void) {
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
        if let displayFrame, !screens().contains(displayFrame) { onInterrupt() }
    }
}
