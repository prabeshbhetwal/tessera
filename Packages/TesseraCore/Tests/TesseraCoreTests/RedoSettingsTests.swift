import Foundation
import Testing
@testable import TesseraCore

/// ⌃⌥⇧Z and the menu item, in settings saved before Redo existed.
@Suite struct RedoSettingsTests {
    /// `settings` as a build before Redo saved them.
    private func older(_ settings: TesseraSettings = .defaults, dropMenu: Bool = false) throws -> [String: Any] {
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        var menu = try #require(json["menuBarItems"] as? [String: Any])
        menu["redo"] = nil
        json["menuBarItems"] = dropMenu ? nil : menu
        let hotkeys = try #require(json["hotkeys"] as? [[String: Any]])
        json["hotkeys"] = hotkeys.filter { $0["id"] as? String != "redo" }
        return json
    }

    private func decode(_ json: [String: Any]) throws -> TesseraSettings {
        try SettingsStore.decode(JSONSerialization.data(withJSONObject: json)).settings
    }

    private func redo(_ settings: TesseraSettings) -> [HotkeyBinding] { settings.hotkeys.filter { $0.command == .redo } }

    @Test func freshSettingsHaveIt() {
        #expect(redo(.defaults).map(\.hotkey) == [Hotkey(keyCode: 6, modifiers: [.control, .option, .shift])])
        #expect(TesseraSettings.defaults.menuBarItems.redo && TesseraSettings.newInstall.menuBarItems.redo)
        #expect(RedoDefaults.offeringHotkey(.defaults) == .defaults)
    }

    @Test func olderSettingsGetItWithEverythingElseKept() throws {
        var mine = TesseraSettings.defaults
        mine.defaultGap = 15
        mine.menuBarItems.undo = false
        mine.hotkeys.removeAll { $0.id == "undo" || $0.id == "redo" }
        for dropMenu in [false, true] {
            var expected = mine
            expected.hotkeys.append(HotkeyBinding(id: "redo", hotkey: RedoDefaults.hotkey, command: .redo))
            if dropMenu { expected.menuBarItems.undo = true }
            #expect(try decode(older(mine, dropMenu: dropMenu)) == expected)
        }
    }

    @Test func keysInUseAreLeftAlone() throws {
        for enabled in [true, false] {
            var mine = TesseraSettings.defaults
            mine.hotkeys.append(HotkeyBinding(id: "mine", hotkey: RedoDefaults.hotkey, command: .explain, enabled: enabled))
            let read = try decode(older(mine))
            #expect(redo(read).isEmpty)
            #expect(read.hotkeys.last == mine.hotkeys.last)
            #expect(read.menuBarItems.redo)
        }
    }

    @Test func aLayoutsShortcutKeepsTheKeys() throws {
        var mine = TesseraSettings.defaults
        let place = WindowPlace(bundleID: "editor", frame: LayoutFixtures.main.visibleFrame, on: LayoutFixtures.main)
        mine.saveLayout("Writing", places: [try #require(place)])
        mine.hotkeys.append(HotkeyBinding(id: "writing", hotkey: RedoDefaults.hotkey, command: .applyLayout(name: "Writing")))
        let read = try decode(older(mine))
        #expect(redo(read).isEmpty)
        #expect(read.hotkeys.last == mine.hotkeys.last)
        #expect(read.menuBarItems.redo)
    }

    @Test func aDeletedShortcutStaysDeleted() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tessera-redo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("settings.json")
        let original = try JSONSerialization.data(withJSONObject: older())
        try original.write(to: file)

        let store = SettingsStore(fileURL: file)
        let first = await store.load()
        #expect(redo(first.settings).count == 1 && first.repairs.isEmpty && first.saveRefusal == nil)
        // Opening Tessera alone rewrites nothing, so going back to the older version stays safe.
        #expect(try Data(contentsOf: file) == original)

        var edited = first.settings
        edited.hotkeys.removeAll { $0.id == "redo" }
        try await store.save(edited)
        let second = await SettingsStore(fileURL: file).load()
        #expect(second.settings == edited && redo(second.settings).isEmpty)
    }

    @Test func aDamagedMenuSectionDoesNotCountAsOlder() throws {
        var json = try older()
        json["menuBarItems"] = "damaged"
        #expect(redo(try decode(json)).isEmpty)
        var wrongType = try older()
        var menu = try #require(wrongType["menuBarItems"] as? [String: Any])
        menu["redo"] = "damaged"
        wrongType["menuBarItems"] = menu
        let read = try decode(wrongType)
        #expect(redo(read).isEmpty && read.menuBarItems.redo)
    }

    @Test func importAndExportKeepIt() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tessera-redo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SettingsStore(fileURL: dir.appendingPathComponent("settings.json"))
        let exported = dir.appendingPathComponent("exported.json")
        var mine = TesseraSettings.defaults
        mine.menuBarItems.redo = false
        mine.hotkeys.removeAll { $0.id == "redo" }
        mine.hotkeys.append(HotkeyBinding(id: "again", hotkey: Hotkey(keyCode: 6, modifiers: [.command, .option]), command: .redo))
        try await store.export(mine, to: exported)
        let back = try await store.importSettings(from: exported)
        #expect(back.settings == mine)

        let old = dir.appendingPathComponent("old.json")
        try JSONSerialization.data(withJSONObject: older()).write(to: old)
        let updated = try await store.importSettings(from: old)
        #expect(redo(updated.settings).count == 1)
    }
}
