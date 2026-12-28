import AppKit
import CoreGraphics
import TesseraCore

/// Lists screens with stable IDs and their resolved grid profiles. Refreshes on screen changes.
@MainActor
final class DisplayService {
    private(set) var displays: [DisplayContext] = [] {
        didSet {
            guard oldValue.map(\.id.storageKey) != displays.map(\.id.storageKey) || oldValue.map(\.frame) != displays.map(\.frame) else { return }
            onScreensReplaced?()
        }
    }
    /// A refresh found other screens, or the same ones moved or under other keys. Waking posts no screen notification.
    var onScreensReplaced: (@MainActor () -> Void)?
    var onWillChange: (@MainActor () -> Void)?
    var onChange: (@MainActor () -> Void)?

    private struct GridSettings: Equatable {
        let sizing: SizingConstants
        let overrides: [String: DisplayProfile]
        let gap: Double
        let padding: Double

        init(_ settings: TesseraSettings) {
            sizing = settings.sizing
            overrides = settings.displayOverrides
            gap = settings.defaultGap
            padding = settings.defaultPadding
        }
    }

    private let settings: @MainActor () -> TesseraSettings
    private let suppliedSnapshots: (@MainActor () -> [DisplayContext])?
    private var lastGridSettings: GridSettings?
    // ponytail: never removed; the service lives for the app's lifetime and the block holds self weakly.
    private var observer: NSObjectProtocol?

    init(settings: @escaping @MainActor () -> TesseraSettings, displays: [DisplayContext]? = nil,
         snapshotProvider: (@MainActor () -> [DisplayContext])? = nil, initialTopology: WindowTopology? = nil) {
        self.settings = settings
        if let snapshotProvider { suppliedSnapshots = snapshotProvider }
        else if let displays { suppliedSnapshots = { displays } }
        else { suppliedSnapshots = nil }
        if let initialTopology { refresh(GridSettings(settings()), topology: initialTopology) }
        else { refresh() }
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.onWillChange?()
                self?.refresh()
                self?.onChange?()
            }
        }
    }

    /// Height of the primary (menu-bar) screen, used for AX ↔ AppKit conversion. 0 when headless.
    static var primaryHeight: CGFloat { CGDisplayBounds(CGMainDisplayID()).height }

    func refresh(using topology: WindowTopology? = nil) {
        refresh(GridSettings(settings()), topology: topology)
    }

    /// Appearance edits reuse the current display snapshot and avoid WindowServer round trips.
    /// The one place display families are registered after launch: only an edit or import can bring new ones, and they
    /// change connected displays' storage keys.
    func refreshForSettingsChange() {
        let settings = settings()
        let newFamilies = WindowTopology.registerQualifiedFamilies(in: settings)
        let current = GridSettings(settings)
        guard newFamilies || current != lastGridSettings else { return }
        refresh(current)
    }

    private func refresh(_ current: GridSettings, topology: WindowTopology? = nil) {
        lastGridSettings = current
        if let suppliedSnapshots { displays = suppliedSnapshots(); return }
        displays = Self.connectedScreens(using: current, topology: topology).map(\.context)
    }

    func display(containing p: CGPoint) -> DisplayContext? {
        displays.display(at: p)
    }

    static func connectedScreens(settings: TesseraSettings) -> [(screen: NSScreen, context: DisplayContext)] {
        connectedScreens(using: GridSettings(settings))
    }

    private static func connectedScreens(using current: GridSettings, topology initial: WindowTopology? = nil)
        -> [(screen: NSScreen, context: DisplayContext)] {
        let screens = NSScreen.screens
        // Use one Core Graphics topology for all screens, with the same key assignment as mutation tickets.
        let topology = initial ?? WindowTopology.system()
        let identities = Dictionary(uniqueKeysWithValues: topology.displays.compactMap { display in
            display.identity.map { (display.number, $0) }
        })
        return screens.compactMap { screen in
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            guard let number = screen.deviceDescription[key] as? NSNumber,
                  let id = identities[number.uint32Value] else { return nil }
            let visible = screen.visibleFrame
            // Sized before padding, so padding never costs a column.
            let range = SizingRule.range(for: visible.size, constants: current.sizing)
            let stored = id.storedProfile(in: current.overrides)
            let profile = DisplayProfile.resolved(stored: stored, range: range, gap: current.gap, padding: current.padding)
            return (screen, DisplayContext(id: id, frame: screen.frame, visibleFrame: visible, range: range, profile: profile))
        }
    }
}
