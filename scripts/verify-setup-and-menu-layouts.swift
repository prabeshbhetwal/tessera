import AppKit
import SwiftUI
import TesseraCore

/// Named layouts and Restore My Desk in the menu and in Settings (PRO-203).
extension VerifySetupAndMenu {
    private static func place(_ bundleID: String, _ x: Double, _ width: Double, on display: DisplayContext = MenuFixture.display) -> WindowPlace {
        WindowPlace(bundleID: bundleID, display: display.id.storageKey, rect: UnitRect(x: x, y: 0, width: width, height: 1))
    }

    private static var layouts: [NamedLayout] {
        [NamedLayout(id: "writing", name: "Writing", places: [place("com.apple.TextEdit", 0, 0.6), place("com.apple.Safari", 0.6, 0.4)]),
         NamedLayout(id: "coding", name: "Coding", places: [place("com.apple.Terminal", 0, 0.5), place("com.apple.Safari", 0.5, 0.25),
                                                             place("com.apple.Safari", 0.75, 0.25), place("com.apple.Notes", 0, 1, on: MenuFixture.portrait)]),
         NamedLayout(id: "meeting", name: "Meeting", places: [place("com.apple.FaceTime", 0.1, 0.8)])]
    }

    private static func settings(_ base: TesseraSettings = .newInstall) -> TesseraSettings {
        var settings = base
        settings.namedLayouts = layouts
        settings.hotkeys.append(HotkeyBinding(id: "w", hotkey: Hotkey(keyCode: 18, modifiers: [.control, .option, .shift]),
                                              command: .applyLayout(name: "Writing"), enabled: true))
        return settings
    }

    static func verifyLayouts(_ checks: Checks) {
        let none = MenuFixture(.newInstall)
        none.open()
        checks.expect(!none.shown.contains("Layouts"), "Layouts stays out of the menu until there is one")
        let fixture = MenuFixture(settings()), menu = fixture.menu!
        fixture.open()
        let row = fixture.shown.firstIndex(of: "Tile All Windows") ?? 0
        checks.expect(Array(fixture.shown[row...].prefix(4)) == ["Tile All Windows", "Restore My Desk", "Layouts", "Snap Front Window"],
                      "Restore My Desk and Layouts sit under Tile All Windows")
        let items = menu.layouts.submenu?.items ?? []
        checks.expect(items.map(\.title) == ["Writing", "Coding", "Meeting", "", "Manage Layouts…"], "The submenu lists the layouts, then Manage Layouts…")
        checks.expect(items.first?.keyEquivalent == "1", "A layout shows its shortcut")
        fixture.click(items[1])
        fixture.click(menu.restoreDesk)
        checks.expect(fixture.ran == [.applyLayout(name: "Coding"), .restoreDesk], "Clicking runs the command through the usual path")
        fixture.model.settings.menuBarItems.layoutsSubmenu = false
        fixture.model.settings.menuBarItems.restoreDesk = false
        fixture.open()
        checks.expect(!fixture.shown.contains("Layouts") && !fixture.shown.contains("Restore My Desk"), "Customise menu items hides both")
        let blocked = MenuFixture(settings(), granted: false)
        blocked.open()
        checks.expect(!blocked.menu.layouts.isEnabled && !blocked.menu.restoreDesk.isEnabled, "Without permission both are greyed")

        let kept = { (settings: TesseraSettings) in
            SettingsSplitsEffect(settings: settings, anchor: "Restore Defaults", displays: []).kept.map { "\($0.title) \($0.value)" }
        }
        checks.expect(kept(settings()) == ["Layouts kept 3"] && kept(.newInstall).isEmpty,
                      "Restore Defaults’ preview counts the named layouts it keeps, and never says 0")
        let turnedOff = SettingsSplitsEffect.defaultsSummary(remembering: false)
        checks.expect(turnedOff.contains("remembered desks are kept") && turnedOff.contains("remembers where windows settle again")
                      && !SettingsSplitsEffect.defaultsSummary(remembering: true).contains("again"),
                      "It says remembered desks stay, and that remembering turns back on when it was off")
        let drawn = { (remembers: Bool) -> Data? in
            var current = settings()
            current.remembersDesk = remembers
            let effect = SettingsSplitsEffect(settings: current, anchor: "Restore Defaults", displays: [])
            return ImageRenderer(content: effect.frame(width: 300)).nsImage?.tiffRepresentation
        }
        checks.expect(drawn(true) != nil && drawn(true) == drawn(true) && drawn(true) != drawn(false), "And the preview shows it")
        // The missing layout's shortcut comes first and has the same keys.
        var clash = settings()
        clash.hotkeys.insert(HotkeyBinding(id: "gone", hotkey: clash.hotkeys.last!.hotkey, command: .applyLayout(name: "Gone"), enabled: true), at: 0)
        let warnings = ShortcutsPane.conflicts(in: clash, systemHotkeys: [])
        checks.expect(warnings["w"] == nil && warnings["gone"]?.contains("missing") == true, "A missing layout’s shortcut clashes with nothing in Shortcuts")
        checks.expect(CycleShortcutStatus.selection(for: .applyLayout(name: "Writing"), in: clash).status == .assigned(clash.hotkeys.last!.hotkey),
                      "Nor beside a named layout")
        let off = RestoreDeskSection.forgetMessage(remembering: false)
        checks.expect(!off.contains("settle again") && off != RestoreDeskSection.forgetMessage(remembering: true),
                      "With remembering off, Forget doesn’t promise that Tessera will remember again")

        var edited = settings()
        edited.renameLayout("writing", to: "Drafting")
        checks.expect(edited.hotkeys.last?.command == .applyLayout(name: "Drafting"), "A renamed layout keeps its shortcut")
        let navigation = SettingsNavigation(), model = SettingsModel(settings: settings())
        navigation.revealShortcut(for: .applyLayout(name: "Coding"), named: "Coding", model: model)
        checks.expect(navigation.pane == .shortcuts && navigation.shortcutDraft?.command == .applyLayout(name: "Coding"),
                      "Set Shortcut… opens a recorder for the layout in Shortcuts")
        if let draft = navigation.shortcutDraft {
            navigation.saveCycleShortcut(Hotkey(keyCode: 19, modifiers: [.control, .option]), draftID: draft.id, model: model)
        }
        checks.expect(model.settings.hotkeys.last?.command == .applyLayout(name: "Coding") && model.settings.hotkeys.last?.enabled == true,
                      "Recording one saves it with the other shortcuts")
    }

    static func renderLayouts(to output: URL) async throws {
        let displays = [MenuFixture.display]
        for (scheme, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            func form(_ title: String, _ model: SettingsModel, height: CGFloat = 560) throws {
                try picture(Form {
                    NamedLayoutsSection(model: model, displays: displays)
                    RestoreDeskSection(model: model, displays: displays)
                }.formStyle(.grouped), size: CGSize(width: 560, height: height), scheme, "layouts-\(title)-\(name)", output)
            }
            try form("empty", SettingsModel(settings: .newInstall), height: 420)
            let model = SettingsModel(settings: settings())
            for (layout, hours) in [(layouts[0], 5.0), (layouts[2], 3), (layouts[1], 2)] {
                model.deskMemory.desks.insert(SavedDesk(displays: DeskMemory.key(for: displays)!,
                                                        windows: layout.places.map { .init(place: $0, identity: nil) },
                                                        updated: Date().addingTimeInterval(-3600 * hours)), at: 0)
            }
            model.settings.namedLayouts[1].name = "Coding with the reference manual open on the tall display beside it"
            try form("saved", model)
            model.settings.remembersDesk = false
            try form("not-remembering", model)
            try picture(GeneralPane(model: model, menuItemsExpanded: true), size: CGSize(width: 560, height: 1000), scheme, "layouts-general-\(name)", output)
            try picture(ShortcutsPane(model: model, navigation: SettingsNavigation()), size: CGSize(width: 560, height: 1100), scheme,
                        "layouts-shortcuts-\(name)", output)
            for anchor in ["Named layouts", "Restore desk", "Remember where windows settle", "Restore Defaults"] {
                try picture(SettingsSplitsEffect(settings: model.settings, anchor: anchor, displays: displays).padding(16),
                            size: CGSize(width: 300, height: 260), scheme, "layouts-preview-\(anchor.suffix(8).lowercased())-\(name)", output)
            }
            var twoDisplays = settings()
            twoDisplays.namedLayouts.swapAt(1, 2)
            try picture(SettingsSplitsEffect(settings: twoDisplays, anchor: "Named layouts", displays: displays).padding(16),
                        size: CGSize(width: 300, height: 260), scheme, "layouts-preview-two-displays-\(name)", output)
            try picture(SettingsSplitsEffect(settings: .newInstall, anchor: "Named layouts", displays: displays).padding(16),
                        size: CGSize(width: 300, height: 260), scheme, "layouts-preview-none-saved-\(name)", output)

            try picture(VStack(spacing: 20) {
                LayoutNameSheet(naming: .init(layout: nil), problem: { _ in nil }) { _ in }
                LayoutNameSheet(naming: .init(layout: layouts[0]), problem: { _ in model.settings.layoutNameProblem("Coding") }) { _ in }
            }, size: CGSize(width: 400, height: 380), scheme, "layouts-naming-\(name)", output)
            try picture(SplitsPane(model: model, displays: displays), size: CGSize(width: 640, height: 1700), scheme, "layouts-splits-pane-\(name)", output)

            let fixture = MenuFixture(settings())
            fixture.open()
            await fixture.answer()
            try picture(HStack(alignment: .top, spacing: 12) {
                MenuDrawing(menu: fixture.menu.menu)
                MenuDrawing(menu: fixture.menu.layouts.submenu!)
            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading),
                        size: CGSize(width: 690, height: 430), scheme, "layouts-menu-\(name)", output)

            let desk = ArrangeReport(subject: .desk, moved: 5, settled: 2, skips: [.notOpen("Preview")], away: 1, from: "9:40 am")
            var refused = ArrangeReport(subject: .desk, moved: 2, settled: 0, skips: [.refused("Terminal")], from: "9:40 am")
            refused.triesAgain = true
            let oldest = ArrangeReport(subject: .desk, moved: 0, settled: 0, skips: [], from: "Mon 9:40 am", oldest: .inPlace)
            let layout = ArrangeReport(subject: .layout("Coding"), moved: 3, settled: 0, skips: [.displayMissing("Notes"), .notOpen("Terminal")])
            let kinds: [HelpEventKind] = [.arranged(desk, reasons: desk.reasons { $0 }), .arranged(refused, reasons: refused.reasons { $0 }), .arranged(oldest, reasons: []), .arranged(layout, reasons: layout.reasons { $0 }),
                                          .layoutSaved(name: "Writing", windows: 2, updated: false)]
            let steps: [CoachStep] = kinds.flatMap { kind in
                var event = HelpEvent.windowless(kind, source: .menu, display: MenuFixture.display)
                if case .arranged(let report, _) = kind, report.moved > 0 { event.undoMarker = 1 }
                return CoachScript.steps(for: event)
            }
            let lines: [String] = [desk, oldest, layout].map { report in report.message { $0 } } + ["Nothing to restore yet for these displays", "Saved Writing · 2 windows"]
            try picture(VStack(alignment: .leading, spacing: 14) {
                ForEach(steps.indices, id: \.self) { index in
                    CoachCardView(step: steps[index], index: 0, count: 1, age: "1 minute ago", keyable: true, canBrowseEarlier: true, canBrowseLater: false,
                                  showsJournalControls: true, showsDontShow: false, onAction: { _ in }, onBrowse: { _ in }, onDontShow: {}, onClose: {})
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
                }
                ForEach(lines, id: \.self) { Text($0).padding(.horizontal, 20).padding(.vertical, 10).background(Capsule().fill(.quaternary)) }
            }.padding(24), size: CGSize(width: 640, height: 1120), scheme, "layouts-messages-\(name)", output)
        }
    }
}
