import AppKit
import SwiftUI
import TesseraCore

// This fixture only compiles Settings. The application delegate and its services never start.
enum AppDelegate {
    static let urlAutomationEnabledKey = "urlAutomationEnabled"
}

@MainActor
enum SocketServer {
    static var lastFailureMessage: String?
}

struct FixtureFailure: LocalizedError {
    let detail: String
    var errorDescription: String? { detail }
}

@MainActor
final class FixtureWindow: NSWindow {
    // Treat this fixture as key for local shortcut dispatch without ordering the window.
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }

    static func holding(_ content: some View, size: CGSize, appearance: NSAppearance.Name = .darkAqua) -> FixtureWindow {
        let controller = NSHostingController(rootView: content)
        controller.sizingOptions = []
        let window = FixtureWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.title = "Tessera Settings"
        window.titleVisibility = .hidden
        window.toolbarStyle = .unifiedCompact
        window.appearance = NSAppearance(named: appearance)
        window.setContentSize(size)
        window.isReleasedWhenClosed = false
        return window
    }

    func bitmap(after delay: TimeInterval = 0.35, includingChrome: Bool = true) throws -> NSBitmapImageRep {
        contentView?.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(delay))
        try require(!isVisible, "Fixture window became visible")
        let frame = includingChrome ? (contentView?.superview ?? contentView) : contentView
        guard let frame else { throw FixtureFailure(detail: "Settings window has no content") }
        frame.layoutSubtreeIfNeeded()
        guard let image = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else {
            throw FixtureFailure(detail: "Could not render Settings")
        }
        frame.cacheDisplay(in: frame.bounds, to: image)
        return image
    }
}

@MainActor
final class SettingsFixture {
    let model: SettingsModel
    let navigation: SettingsNavigation
    let window: FixtureWindow

    init(_ pane: SettingsPane, appearance: NSAppearance.Name = .darkAqua,
         size: CGSize = CGSize(width: SettingsView.width, height: SettingsView.height),
         compactSidebar: Bool = false, sidebarWidth: CGFloat = 0,
         initialSettings: TesseraSettings = .defaults, displays: [DisplayContext]? = nil) {
        var settings = initialSettings
        settings.searchUsesAppleIntelligence = false
        model = SettingsModel(settings: settings)
        navigation = SettingsNavigation()
        navigation.pane = pane
        navigation.compactSidebar = compactSidebar
        navigation.sidebarWidth = sidebarWidth
        let display = DisplayContext(
            id: DisplayID(vendor: 1, model: 1, serial: 1, uuid: nil),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 945),
            range: ColumnRange(minCols: 2, maxCols: 2, defaultCols: 2, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 2, gap: 8, padding: 8)
        )
        let root = SettingsView(model: model, navigation: navigation, displays: displays ?? [display])
        window = .holding(root, size: size, appearance: appearance)
        window.level = model.settings.keepsSettingsOnTop ? .floating : .normal
    }

    func capture(_ name: String, in output: URL) throws -> NSBitmapImageRep {
        let image = try window.bitmap()
        try writeBitmap(image, named: name, in: output)
        return image
    }

    func shortcut(_ key: String, code: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, characters: key,
                                          charactersIgnoringModifiers: key, isARepeat: false, keyCode: code) else { return false }
        return window.performKeyEquivalent(with: event)
    }
}

func require(_ condition: Bool, _ detail: String) throws {
    if !condition { throw FixtureFailure(detail: detail) }
}

@MainActor
func writeBitmap(_ image: NSBitmapImageRep, named name: String, in output: URL) throws {
    guard let png = image.representation(using: .png, properties: [:]) else {
        throw FixtureFailure(detail: "Could not encode Settings for \(name)")
    }
    try png.write(to: output.appendingPathComponent(name + ".png"), options: .withoutOverwriting)
}

@MainActor
func verifyPixelChange(from before: NSBitmapImageRep, to after: NSBitmapImageRep,
                               horizontalRegion: Range<Double>, description: String) throws {
    let width = before.pixelsWide
    let height = before.pixelsHigh
    try require(after.pixelsWide == width && after.pixelsHigh == height, "Render dimensions changed")
    let start = Int(Double(width) * horizontalRegion.lowerBound)
    let end = Int(Double(width) * horizontalRegion.upperBound)
    var changed = 0
    for y in stride(from: 32, to: height - 24, by: 9) {
        for x in stride(from: start, to: end, by: 9) {
            if before.colorAt(x: x, y: y) != after.colorAt(x: x, y: y) { changed += 1 }
        }
    }
    try require(changed > 20, "\(description) changed only \(changed) sampled pixels")
    print("PASS \(description) (\(changed) changed pixel samples)")
}

@main
struct VerifySettingsPreview {
    @MainActor
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { throw FixtureFailure(detail: "Pass a PNG output directory") }
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try verifyScreenNamesBootstrap()
        let application = NSApplication.shared
        var menuSettings = TesseraSettings.defaults
        let undoItem = NSMenuItem(title: "Undo Last Move", action: nil, keyEquivalent: "")
        undoItem.showShortcut(for: .undo, in: menuSettings.hotkeys, visible: menuSettings.showsMenuShortcuts)
        try require(!undoItem.keyEquivalent.isEmpty, "Expected the default Undo shortcut in the menu")
        menuSettings.hotkeysEnabled = false
        undoItem.showShortcut(for: .undo, in: menuSettings.hotkeys, visible: menuSettings.showsMenuShortcuts)
        try require(undoItem.keyEquivalent.isEmpty && undoItem.keyEquivalentModifierMask.isEmpty, "Paused hotkeys left an Undo label")
        _ = application.setActivationPolicy(.prohibited)
        if let icon = Bundle.main.url(forResource: "AppIcon", withExtension: "png").flatMap(NSImage.init(contentsOf:)) {
            application.applicationIconImage = icon
        }

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let general = SettingsFixture(.general, appearance: appearance)
            general.navigation.inspect("Keep Settings on top", in: "general")
            _ = try general.capture("settings-general-\(name)", in: output)
            general.window.close()
            for pane in SettingsPane.allCases where pane != .general && pane != .ring {
                // The dark Window Preview sequence below also checks the model transitions.
                if pane == .preview && name == "dark" { continue }
                let fixture = SettingsFixture(pane, appearance: appearance)
                _ = try fixture.capture("settings-\(pane.key)-\(name)", in: output)
                fixture.window.close()
            }
        }

        let preview = SettingsFixture(.preview)
        _ = try preview.capture("settings-window-preview-dark", in: output)
        try require(preview.navigation.inspectedEntry == nil, "Window Preview started with a stale selection")
        let defaultOpacity = preview.model.settings.preview.opacity
        preview.model.settings.preview.opacity = 0.85
        let previewAfter = try preview.capture("settings-window-preview-opacity-updated-dark", in: output)
        try require(preview.navigation.inspectedEntry?.id == "preview/Fill opacity", "Fill opacity did not select its preview")
        preview.model.settings.preview.opacity = defaultOpacity
        let previewBefore = try preview.capture("settings-window-preview-opacity-default-dark", in: output)
        try require(preview.navigation.inspectedEntry?.id == "preview/Fill opacity", "Fill opacity selection was lost")
        try verifyPixelChange(from: previewBefore, to: previewAfter, horizontalRegion: 0.76..<0.98,
                              description: "Window Preview opacity updates the right panel")
        preview.window.close()

        let ringLight = SettingsFixture(.ring, appearance: .aqua)
        _ = try ringLight.capture("settings-ring-light", in: output)
        ringLight.window.close()

        let ring = SettingsFixture(.ring)
        let ringBefore = try ring.capture("settings-ring-dark", in: output)
        try require(ring.navigation.inspectedEntry == nil, "Ring started with a stale selection")
        ring.model.settings.ring.radius = 74
        let ringAfter = try ring.capture("settings-ring-radius-updated-dark", in: output)
        try require(ring.navigation.inspectedEntry?.id == "ring/Radius", "Radius did not select its preview")
        try verifyPixelChange(from: ringBefore, to: ringAfter, horizontalRegion: 0.76..<0.98,
                              description: "Ring radius updates the right panel")
        ring.window.close()

        let compact = SettingsFixture(.preview, size: CGSize(width: 460, height: 430))
        let open = try compact.capture("settings-compact-preview-dark", in: output)
        try require(compact.shortcut("p", code: 35, modifiers: [.command, .option]), "Option–Command–P was unhandled")
        let closed = try compact.capture("settings-compact-preview-closed-dark", in: output)
        try verifyPixelChange(from: open, to: closed, horizontalRegion: 0.25..<0.92,
                              description: "Option–Command–P collapses the compact preview")
        try require(compact.shortcut("6", code: 22, modifiers: .command), "Command–6 was unhandled")
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        try require(compact.navigation.pane == .splits, "Command–6 did not open Splits in the compact layout")
        compact.window.close()
        print("PASS Command–6 opens Splits in compact Settings")
        try verifyPreviewRouting()
        try verifySettingsConsistency(in: output)
        try verifySettingsSeams()
        try verifySettingsBehaviour(in: output)
        try verifySettingsPersistence()
        try verifySidebarGeometry(in: output)
        try verifyAutomaticMotion(in: output)
        try captureFullWindowExamples(in: output)
        try verifyVisualExamples(in: output)
        print("Rendered Settings to \(output.path)")
    }
}
