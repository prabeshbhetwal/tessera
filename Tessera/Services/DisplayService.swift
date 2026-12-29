import AppKit
import CoreGraphics
import TesseraCore

/// Lists screens with stable IDs and their resolved grid profiles. Refreshes on screen changes.
@MainActor
final class DisplayService {
    private(set) var displays: [DisplayContext] = []
    var onWillChange: (@MainActor () -> Void)?
    var onScreenParametersChange: (@MainActor () -> Void)?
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
                self?.refresh(forcePublication: true)
                self?.onScreenParametersChange?()
            }
        }
    }

    /// Height of the primary (menu-bar) screen, used for AX ↔ AppKit conversion. 0 when headless.
    static var primaryHeight: CGFloat { CGDisplayBounds(CGMainDisplayID()).height }

    func refresh(using topology: WindowTopology? = nil, forcePublication: Bool = false) {
        refresh(GridSettings(settings()), topology: topology, forcePublication: forcePublication)
    }

    /// Appearance edits reuse the current display snapshot and avoid WindowServer round trips.
    /// Registers display families too: an edit or import can bring new ones, and they change connected displays' storage
    /// keys.
    func refreshForSettingsChange() {
        let settings = settings()
        let newFamilies = WindowTopology.registerQualifiedFamilies(in: settings)
        let current = GridSettings(settings)
        guard newFamilies || current != lastGridSettings else { return }
        refresh(current)
    }

    /// Something stored outside the settings names these displays. When that tells twins apart that Tessera took for one
    /// display, their storage keys change, so everyone hears about it as they would a display change.
    func registerFamilies(from storageKeys: [String]) {
        guard WindowTopology.registerQualifiedFamilies(from: storageKeys) else { return }
        onWillChange?()
        refresh()
        onScreenParametersChange?()
    }

    private func refresh(_ current: GridSettings, topology: WindowTopology? = nil, forcePublication: Bool = false) {
        lastGridSettings = current
        let previous = displays
        displays = suppliedSnapshots?() ?? Self.connectedScreens(using: current, topology: topology).map(\.context)
        let sameGeometry = previous.count == displays.count && zip(previous, displays).allSatisfy {
            $0.id == $1.id && $0.frame == $1.frame && $0.visibleFrame == $1.visibleFrame
        }
        if forcePublication || !sameGeometry { onChange?() }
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
