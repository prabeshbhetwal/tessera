import AppKit
import SwiftUI
import TesseraCore

/// Pictures of every setup step, and drawings of the real menu's items (macOS draws a menu only on screen).
extension VerifySetupAndMenu {
    static func renderEverything(_ checks: Checks, to output: URL) async throws {
        let access = TriggerAccess.shared
        defer { SetupProgress().windowClosed() }
        for (scheme, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            func setup(_ step: Int, _ title: String, model: SettingsModel = SettingsModel(settings: .newInstall), snap: SetupSnap = SetupSnap()) throws {
                try picture(OnboardingView(startStep: step, model: model, snap: snap) {}, size: CGSize(width: 600, height: 500),
                            scheme, "setup-\(title)-\(name)", output)
            }
            access.state = .missing
            try setup(1, "2-permission")
            access.state = .working
            try setup(0, "1-welcome")
            let snap = SetupSnap()
            snap.lookForWindow = { true }
            try setup(2, "3-move-before", snap: snap)
            snap.lookForWindow = { false }
            try setup(2, "3-move-no-window", snap: snap)
            snap.lookForWindow = { true }
            snap.listeningSince = Date()
            let right = event(CGRect(x: 500, y: 0, width: 500, height: 800))
            snap.record(right, of: 1, receipt: MoveReceipt(), began: Date())
            try setup(2, "3-move-already-there", snap: snap)
            snap.listeningSince = Date()
            snap.record(right, of: 1, receipt: MoveReceipt(moved: true, undoMarker: 1), began: Date())
            try setup(2, "3-move-after", snap: snap)
            snap.undo = { _ in "Something else moved since this snap." }
            await snap.undoMove()
            try setup(2, "3-move-undo-unavailable", snap: snap)
            snap.listeningSince = Date()
            snap.record(right, of: 1, receipt: MoveReceipt(moved: true), began: Date())
            try setup(2, "3-move-no-undo-marker", snap: snap)
            snap.listeningSince = Date()
            snap.record(right, of: 1, receipt: MoveReceipt(moved: true, undoMarker: 2), began: Date())
            snap.undo = { _ in nil }
            await snap.undoMove()
            try setup(2, "3-move-undone", snap: snap)
            var settings = TesseraSettings.defaults
            settings.splitFillsClosedGap = false
            let mix = SettingsModel(settings: settings)
            var writes = 0
            mix.onChange = { _ in writes += 1 }
            try setup(4, "4-ready", model: mix)
            checks.expect(writes == 0 && mix.settings.splitTilesNewWindow && !mix.settings.splitFillsClosedGap,
                          "Going through setup again changes no setting by itself (\(name))")
            settings.showMenuBarIcon = false
            try setup(4, "4-ready-no-menu", model: SettingsModel(settings: settings))
            settings.trigger = TriggerChord(keyCodes: [61, 54])
            settings.ring.directions = false
            try setup(2, "3-pointing", model: SettingsModel(settings: settings))
            settings.trigger = TriggerChord(keyCodes: [])
            try setup(2, "3-snap-shortcut", model: SettingsModel(settings: settings))
            settings.hotkeysEnabled = false
            try setup(2, "3-snap-settings", model: SettingsModel(settings: settings))

            func menu(_ title: String, _ fixture: MenuFixture, submenus: Bool = false) async throws {
                fixture.open()
                await fixture.answer()
                try picture(HStack(alignment: .top, spacing: 12) {
                    MenuDrawing(menu: fixture.menu.menu)
                    if submenus, let snap = fixture.menu.snap.submenu, let last = fixture.menu.solo.submenu, let columns = fixture.menu.columns.submenu {
                        MenuDrawing(menu: snap); MenuDrawing(menu: last); MenuDrawing(menu: columns)
                    }
                }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading),
                            size: CGSize(width: submenus ? 1400 : 380, height: submenus ? 500 : 400), scheme, "menu-\(title)-\(name)", output)
            }
            try await menu("normal", MenuFixture(.newInstall), submenus: true)
            try await menu("earlier-install", MenuFixture())
            try await menu("finish-setup", MenuFixture(.newInstall, unfinished: 2))
            let paused = MenuFixture()
            paused.model.isTilingPaused = true
            try await menu("paused", paused)
            try await menu("no-permission", MenuFixture(.newInstall, granted: false))
            try picture(SplitsPane(model: paused.model, displays: []), size: CGSize(width: 640, height: 900), scheme, "splits-paused-note-\(name)", output)
        }
    }

    static func picture(_ content: some View, size: CGSize, _ scheme: NSAppearance.Name, _ name: String, _ output: URL) throws {
        let controller = NSHostingController(rootView: content.background(Color(nsColor: .windowBackgroundColor)))
        controller.sizingOptions = []
        // Never ordered in, so nothing appears on this Mac.
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme)
        window.setContentSize(size)
        controller.view.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        guard !window.isVisible, let image = controller.view.bitmapImageRepForCachingDisplay(in: controller.view.bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        controller.view.cacheDisplay(in: controller.view.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + ".png"))
        window.close()
    }
}

/// The items of an `NSMenu` as they stand: titles, ticks, greyed ones, shortcuts and separators.
struct MenuDrawing: View {
    let menu: NSMenu

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(menu.items.enumerated()).filter { !$0.element.isHidden }, id: \.offset) { _, item in
                if item.isSeparatorItem {
                    Divider().padding(.vertical, 5).padding(.horizontal, 10)
                } else {
                    HStack(spacing: 6) {
                        Text(item.state == .on ? "✓" : "").frame(width: 12)
                        Text(item.title)
                        Spacer(minLength: 24)
                        Text(item.submenu == nil ? keys(item) : "›").foregroundStyle(.secondary)
                    }
                    .foregroundStyle(item.isEnabled ? .primary : .tertiary)
                    .padding(.horizontal, 10)
                    .frame(height: 23)
                }
            }
        }
        .font(.system(size: 13))
        .padding(.vertical, 5)
        .frame(width: 310)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor)))
    }

    private func keys(_ item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        let mask = item.keyEquivalentModifierMask
        let arrows = [NSLeftArrowFunctionKey: "←", NSRightArrowFunctionKey: "→", NSUpArrowFunctionKey: "↑", NSDownArrowFunctionKey: "↓", 13: "↩"]
        let key = item.keyEquivalent.unicodeScalars.first.flatMap { arrows[Int($0.value)] } ?? item.keyEquivalent.uppercased()
        return (mask.contains(.control) ? "⌃" : "") + (mask.contains(.option) ? "⌥" : "") + (mask.contains(.shift) ? "⇧" : "")
            + (mask.contains(.command) ? "⌘" : "") + key
    }
}
