import CoreGraphics
import Foundation
import Testing
import TesseraCore

@Suite struct NamedLayoutSettingsTests {
    private let place = LayoutFixtures.place("com.example.editor", LayoutFixtures.half(.leftHalf, LayoutFixtures.main),
                                             LayoutFixtures.main)

    private func object(_ settings: TesseraSettings) throws -> [String: Any] {
        let bytes = try JSONEncoder().encode(settings)
        return try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }

    private func decode(_ object: [String: Any]) throws -> (settings: TesseraSettings, repairs: [String]) {
        let decoded = try SettingsStore.decode(JSONSerialization.data(withJSONObject: object))
        return (decoded.settings, decoded.repairs)
    }

    private func shortcut(_ id: String, _ command: Command) -> HotkeyBinding {
        HotkeyBinding(id: id, hotkey: Hotkey(keyCode: 0, modifiers: [.control]), command: command)
    }

    @Test func olderSettingsLoadWithNoLayoutsAndTheDefaults() throws {
        var old = try object(.defaults)
        old["namedLayouts"] = nil
        old["remembersDesk"] = nil
        var menu = try #require(old["menuBarItems"] as? [String: Any])
        menu["layoutsSubmenu"] = nil
        menu["restoreDesk"] = nil
        old["menuBarItems"] = menu
        let loaded = try decode(old)
        #expect(loaded.settings == .defaults)
        #expect(loaded.repairs.isEmpty)
    }

    @Test func savingRenamingAndDeletingKeepShortcutsInStep() {
        var settings = TesseraSettings.defaults
        settings.saveLayout("  Coding\n", places: [place])
        settings.saveLayout("Writing", places: [place])
        settings.hotkeys.append(shortcut("a", .applyLayout(name: "coding")))
        settings.hotkeys.append(shortcut("b", .applyLayout(name: "Writing")))
        let id = settings.namedLayouts[0].id
        settings.renameLayout(id, to: "Work")
        #expect(settings.namedLayouts.map(\.name) == ["Work", "Writing"])
        #expect(settings.hotkeys.first { $0.id == "a" }?.command == .applyLayout(name: "Work"))
        #expect(settings.layoutNameProblem("writing", renaming: id) != nil)
        settings.renameLayout(id, to: "writing")
        #expect(settings.namedLayouts[0].name == "Work")

        settings.saveLayout("work", places: [place, place])
        #expect(settings.namedLayouts.count == 2)
        #expect(settings.namedLayouts[0].places.count == 2)

        settings.deleteLayout(id)
        #expect(settings.namedLayouts.map(\.name) == ["Writing"])
        #expect(settings.hotkeys.contains { $0.id == "a" } == false)
        #expect(settings.hotkeys.contains { $0.id == "b" })
    }

    @Test func damagedLayoutsAreRepairedOneValueAtATime() throws {
        var settings = TesseraSettings.defaults
        var bad = place
        bad.rect.width = 0
        settings.namedLayouts = [
            NamedLayout(id: "1", name: "Coding", places: [place, bad]),
            NamedLayout(id: "1", name: "Coding", places: [place]),
            NamedLayout(id: "3", name: " ", places: [place]),
            NamedLayout(id: "4", name: "Coding 2", places: []),
        ]
        #expect(throws: SettingsError.self) { try SettingsValidation.validate(settings) }
        let repaired = SettingsValidation.repair(settings)
        try SettingsValidation.validate(repaired.settings)
        #expect(repaired.settings.namedLayouts.map(\.name) == ["Coding", "Coding 3", "Untitled", "Coding 2"])
        #expect(repaired.settings.namedLayouts[0].places == [place])
        #expect(Set(repaired.settings.namedLayouts.map(\.id)).count == 4)
        #expect(repaired.repairs.count == 4)
        #expect(SettingsValidation.repair(repaired.settings).repairs.isEmpty)
    }

    @Test func anUnreadableLayoutCostsOnlyItself() throws {
        var settings = TesseraSettings.defaults
        settings.namedLayouts = [NamedLayout(id: "1", name: "Coding", places: [place]),
                                 NamedLayout(id: "2", name: "Writing", places: [place])]
        var raw = try object(settings)
        var layouts = try #require(raw["namedLayouts"] as? [[String: Any]])
        let places = try #require(layouts[0]["places"] as? [[String: Any]])
        layouts[0]["places"] = places + [["bundleID": 4]]
        raw["namedLayouts"] = layouts
        let onePlace = try decode(raw)
        #expect(onePlace.settings == settings)
        #expect(onePlace.repairs == ["Removed an unreadable window place from the named layout “Coding”."])

        layouts[0]["places"] = "nowhere"
        raw["namedLayouts"] = layouts
        let loaded = try decode(raw)
        #expect(loaded.settings.namedLayouts == [settings.namedLayouts[1]])
        #expect(loaded.repairs.count == 1)
    }

    @Test func aLayoutFullOfDamageDoesNotUseUpTheRepairs() throws {
        var settings = TesseraSettings.defaults
        settings.namedLayouts = [NamedLayout(id: "1", name: "Coding", places: [place]),
                                 NamedLayout(id: "2", name: "Writing", places: [place])]
        var raw = try object(settings)
        var layouts = try #require(raw["namedLayouts"] as? [[String: Any]])
        let places = try #require(layouts[0]["places"] as? [Any])
        layouts[0]["places"] = places + Array(repeating: NSNull(), count: 2_001)
        raw["namedLayouts"] = layouts
        raw["remembersDesk"] = "perhaps"
        let loaded = try decode(raw)
        #expect(loaded.settings == settings)
        #expect(loaded.repairs.first == "Removed 2001 unreadable window places from the named layout “Coding”.")
        #expect(loaded.repairs.count == 2)
    }

    @Test func namesThatDifferOnlyByCaseAreOneNameAndShortcutsFollowTheRepair() throws {
        var settings = TesseraSettings.defaults
        settings.namedLayouts = [NamedLayout(id: "1", name: "Coding", places: [place]),
                                 NamedLayout(id: "2", name: "coding", places: [place])]
        settings.hotkeys = [shortcut("a", .applyLayout(name: "coding")), shortcut("b", .applyLayout(name: "Coding")),
                            shortcut("c", .applyLayout(name: "Gone")), shortcut("d", .undo)]
        for index in settings.hotkeys.indices { settings.hotkeys[index].hotkey.keyCode = UInt16(index) }
        #expect(throws: SettingsError.self) { try SettingsValidation.validate(settings) }
        let repaired = SettingsValidation.repair(settings).settings
        try SettingsValidation.validate(repaired)
        #expect(repaired.namedLayouts.map(\.name) == ["Coding", "coding 2"])
        #expect(repaired.hotkeys.map(\.command) == [.applyLayout(name: "coding 2"), .applyLayout(name: "Coding"),
                                                    .applyLayout(name: "Gone"), .undo])
        // A shortcut for a layout that isn't there keeps its place in Settings but never takes its keys.
        #expect(repaired.usableHotkeys.map(\.id) == ["a", "b", "d"])
    }

    @Test func tooManyLayoutsAreCutToTheLimitInTheFileToo() throws {
        var settings = TesseraSettings.defaults
        settings.namedLayouts = (0..<(NamedLayout.capacity + 2)).map {
            NamedLayout(id: "\($0)", name: "Layout \($0)", places: [place])
        }
        let loaded = try decode(object(settings))
        #expect(loaded.settings.namedLayouts.count == NamedLayout.capacity)
        #expect(settings.layoutNameProblem("Another") != nil)
    }

    /// An export is the settings and nothing else: the app, display and shares of a place, and never a desk.
    @Test func anExportHoldsNoTitlesWindowNumbersOrRememberedDesks() throws {
        var settings = TesseraSettings.defaults
        settings.saveLayout("Coding", places: [place])
        let raw = try object(settings)
        #expect(raw["remembersDesk"] as? Bool == true)
        #expect(!raw.keys.contains { $0.lowercased().contains("desk") && $0 != "remembersDesk" })
        let layout = try #require((raw["namedLayouts"] as? [[String: Any]])?.first)
        #expect(Set(layout.keys) == ["id", "name", "places"])
        let saved = try #require((layout["places"] as? [[String: Any]])?.first)
        #expect(Set(saved.keys) == ["bundleID", "display", "rect"])
        #expect(Set((saved["rect"] as? [String: Any] ?? [:]).keys) == ["x", "y", "width", "height"])
    }

    @Test func automationCanApplyALayoutButNotRestoreTheDesk() throws {
        #expect(try CommandParser.parse(arguments: ["layout", "Deep Work"]) == .applyLayout(name: "Deep Work"))
        let link = try #require(URL(string: "tessera://layout/Deep%20Work"))
        #expect(try CommandParser.parse(url: link) == .applyLayout(name: "Deep Work"))
        let slash = try #require(URL(string: "tessera://layout/Work%2FHome"))
        #expect(try CommandParser.parse(url: slash) == .applyLayout(name: "Work/Home"))
        #expect(throws: CommandParseError.self) { try CommandParser.parse(arguments: ["layout"]) }
        for words in [["restore"], ["restoreDesk"], ["desk"], ["layout", "save", "Coding"]] {
            #expect(throws: CommandParseError.self) { try CommandParser.parse(arguments: words) }
        }
    }

    @Test func aPictureOfOneDisplaySaysHowManyTheLayoutCovers() {
        let places = ["a", "a", "b"].map { WindowPlace(bundleID: "editor", display: $0, rect: UnitRect(x: 0, y: 0, width: 1, height: 1)) }
        #expect(NamedLayout(name: "Coding", places: places).sampleCaption == "Coding, 1 of its 2 displays")
        #expect(NamedLayout(name: "Coding", places: Array(places.prefix(2))).sampleCaption == "Coding")
    }

    @Test func failuresThatNameLayoutsOrAppsStayOutOfThePublicLog() {
        let hidden: [Command] = [.restoreDesk, .applyLayout(name: "Coding"), .saveLayout(name: "Coding", replacing: true)]
        for command in hidden { #expect(command.hasPrivateFailure) }
        #expect(!Command.undo.hasPrivateFailure)
    }
}
