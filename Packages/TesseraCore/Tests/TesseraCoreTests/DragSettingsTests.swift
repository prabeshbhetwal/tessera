import Foundation
import Testing
@testable import TesseraCore

@Suite struct DragSettingsTests {
    private func object(_ settings: TesseraSettings) throws -> [String: Any] {
        let data = try JSONEncoder().encode(settings)
        let parsed: Any = try JSONSerialization.jsonObject(with: data)
        let root = parsed as? [String: Any]
        return try #require(root)
    }

    /// What loading and importing both run on a file.
    private func load(_ object: [String: Any]) throws -> (settings: TesseraSettings, repairs: [String]) {
        let migrated = try SettingsMigration.migrate(JSONSerialization.data(withJSONObject: object))
        let decoded = try LenientSettingsDecoder.decode(migrated.data)
        let repaired = SettingsValidation.repair(decoded.settings)
        try SettingsValidation.validate(repaired.settings)
        return (repaired.settings, decoded.repairs + repaired.repairs)
    }

    @Test func anOlderFileSwapsAndDoesNotSnap() throws {
        var old = try object(.defaults)
        old["dragSwapsWindows"] = nil
        old["dragSnap"] = nil
        let loaded = try load(old)
        #expect(loaded.settings.dragSwapsWindows && !loaded.settings.dragSnap.enabled)
        #expect(loaded.settings.dragSnap == DragSnapSettings() && loaded.repairs.isEmpty)
        #expect(loaded.settings.dragSnap.sides && loaded.settings.dragSnap.corners && loaded.settings.dragSnap.top)
    }

    @Test func aFileFromBeforeOneOptionKeepsTheOthers() throws {
        var file = try object(.defaults)
        file["dragSnap"] = ["enabled": true, "corners": false]
        let loaded = try load(file)
        #expect(loaded.settings.dragSnap.enabled && !loaded.settings.dragSnap.corners && loaded.settings.dragSnap.sides)
        #expect(loaded.settings.dragSnap.sharedEdgePause == 0.5 && loaded.repairs.isEmpty)
    }

    @Test func badValuesCostOnlyThemselves() throws {
        var file = try object(.defaults)
        file["dragSwapsWindows"] = "yes"
        file["dragSnap"] = ["enabled": true, "sides": 7, "corners": false, "top": true, "sharedEdgePause": 0]
        file["defaultGap"] = 17
        let loaded = try load(file)
        #expect(loaded.settings.dragSwapsWindows && loaded.settings.defaultGap == 17)
        #expect(loaded.settings.dragSnap.enabled && loaded.settings.dragSnap.sides && !loaded.settings.dragSnap.corners)
        #expect(loaded.settings.dragSnap.sharedEdgePause == 0.2, "A pause is never nothing")
        #expect(loaded.repairs.count == 3 && !loaded.repairs.contains { $0.contains(SettingNames.unknown) })
    }

    @Test func choicesSurviveExportAndImport() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var settings = TesseraSettings.defaults
        settings.dragSwapsWindows = false
        settings.dragSnap.enabled = true
        settings.dragSnap.top = false
        settings.dragSnap.sharedEdgePause = 1.3
        let store = SettingsStore(fileURL: folder.appendingPathComponent("settings.json"))
        let file = folder.appendingPathComponent("export.json")
        try await store.export(settings, to: file)
        #expect(try await store.importSettings(from: file).settings == settings)
    }

    @Test func aPauseOutOfRangeIsNotSaved() {
        var settings = TesseraSettings.defaults
        settings.dragSnap.sharedEdgePause = 0
        #expect(throws: SettingsError.self) { try SettingsValidation.validate(settings) }
        settings.dragSnap.sharedEdgePause = .nan
        #expect(throws: SettingsError.self) { try SettingsValidation.validate(settings) }
        #expect(SettingsValidation.repair(settings).settings.dragSnap.sharedEdgePause == 0.5)
    }

    @Test func searchFindsBoth() {
        func first(_ query: String) -> String? { SettingsSearch.results(for: query).first?.id }
        #expect(first("swap windows") == "splits/Drag a tiled window onto another to swap them")
        #expect(first("drag to snap") == "ring/Snap windows dragged to a screen edge")
    }

    private func event(_ kind: HelpEventKind) -> HelpEvent {
        HelpEvent(kind: kind, source: .hand, displayKey: "d", displayName: "CHG90", apps: ["Notes", "Safari"],
                  frames: [CGRect(x: 0, y: 0, width: 500, height: 600), CGRect(x: 500, y: 0, width: 500, height: 600)],
                  usable: CGRect(x: 0, y: 0, width: 1000, height: 600), portrait: false, key: nil, split: nil, previousSplit: nil, undoMarker: 3)
    }

    @Test func whatJustHappenedExplainsBoth() {
        let swap = CoachScript.steps(for: event(.swapped(app: "Safari", other: "Notes", adjusted: false)))[0]
        #expect(swap.title == "Safari and Notes swapped" && swap.actions.contains(.undoMove))
        #expect(swap.body == "You dropped Safari on Notes, so they traded places. You can turn this off in Settings › Splits.")
        #expect(CoachScript.steps(for: event(.swapped(app: "Safari", other: "Notes", adjusted: true)))[0].body.contains("wouldn’t take the other’s size"))
        let snap = CoachScript.steps(for: event(.snapped(app: "Safari", frame: CGRect(x: 500, y: 0, width: 500, height: 600), neighbours: [])))[0]
        #expect(snap.body == "You dropped Safari at the edge of the screen. Safari now takes up half of CHG90’s width.")
        let stopped = CoachScript.steps(for: event(.stopped(.swap(app: "Safari", other: "Notes"), .failed("Couldn’t swap Safari and Notes"))))[0]
        #expect(stopped.title == "Safari and Notes didn’t swap" && stopped.body == "Couldn’t swap Safari and Notes.")
        #expect(event(.swapped(app: "Safari", other: "Notes", adjusted: false)).moment == nil, "No tip appears by itself")
    }
}
