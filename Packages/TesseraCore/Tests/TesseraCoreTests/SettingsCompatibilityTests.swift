import Foundation
import Testing
@testable import TesseraCore

@Suite struct SettingsCompatibilityTests {
    /// Produced by the beta.34 encoder from commit 2439298 with a 17-point gap.
    @Test func beta34SettingsLoadAndRoundTrip() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "settings-beta34", withExtension: "json", subdirectory: "Fixtures"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("settings.json")
        try FileManager.default.copyItem(at: fixture, to: file)
        let store = SettingsStore(fileURL: file)
        let imported = try await store.importSettings(from: fixture).settings
        let loaded = await store.load()
        #expect(loaded.settings == imported)
        #expect(loaded.settings.keepsSettingsOnTop && loaded.settings.ring.selectionMotionEnabled)
        #expect(loaded.recoveredFrom == nil && loaded.saveRefusal == nil && loaded.repairBackup == nil)
        #expect(loaded.settings.splitNewWindowScope == .everyDisplay)
        #expect(loaded.settings.splitJoinOverflowAction == .keepIntact)
        #expect(!loaded.settings.splitInstantRollback)
        #expect(loaded.settings.tileIncludesCoveredWindows)
        #expect(loaded.settings.defaultGap == 17)
        #expect(try Data(contentsOf: file) == Data(contentsOf: fixture))
        try await store.save(loaded.settings)
        #expect(try await store.importSettings(from: file).settings == imported)
        var adjusted = imported
        adjusted.keepsSettingsOnTop = false
        adjusted.ring.selectionMotionEnabled = false
        try await store.save(adjusted)
        let reopened = try await store.importSettings(from: file).settings
        #expect(!reopened.keepsSettingsOnTop && !reopened.ring.selectionMotionEnabled)
    }

    @Test func malformedTogglesOnlyRepairTheirOwnValues() throws {
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(TesseraSettings.defaults)) as? [String: Any])
        var ring = try #require(object["ring"] as? [String: Any])
        object["settingsWindowOnTop"] = "future-value"
        object["splitJoinOverflowAction"] = "future-overflow"
        object["splitInstantRollback"] = "not-a-bool"
        object["defaultGap"] = 17
        ring["selectionMotion"] = [1, 2]
        object["ring"] = ring

        let decoded = try SettingsStore.decode(JSONSerialization.data(withJSONObject: object))
        #expect(decoded.settings.keepsSettingsOnTop && decoded.settings.ring.selectionMotionEnabled)
        #expect(decoded.settings.splitJoinOverflowAction == .keepIntact && !decoded.settings.splitInstantRollback)
        #expect(decoded.settings.defaultGap == 17)
        #expect(decoded.repairs.count == 4)
        #expect(decoded.repairs.contains { $0.contains("what happens when a new window won’t fit in a row") })
        #expect(decoded.repairs.contains { $0.contains("snapping back immediately when a layout won’t fit") })
    }

    @Test func oversizedLegacyGeometryIsRepairedAndBackedUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("settings.json")
        let store = SettingsStore(fileURL: file)
        var old = TesseraSettings.defaults
        old.ring.radius = 175
        old.preview.cornerRadius = 44
        old.customThemes = [.glass]
        old.customThemes[0].preview.borderWidth = 12
        old.excludedBundleIDs = ["example.excluded"]
        let bytes = try JSONEncoder().encode(old)
        try bytes.write(to: file)
        let imported = try await store.importSettings(from: file)
        #expect(!imported.repairs.isEmpty)
        #expect(try Data(contentsOf: file) == bytes)
        let loaded = await store.load()
        let backup = try #require(loaded.repairBackup)
        #expect(try Data(contentsOf: backup) == bytes)
        #expect(loaded.settings.ring.radius == SettingsGeometryLimits.ringRadius.upperBound)
        #expect(loaded.settings.ring.flickDistance == loaded.settings.ring.outerRadius.rounded(.up))
        #expect(loaded.settings.preview.cornerRadius == SettingsGeometryLimits.maxCornerRadius)
        #expect(loaded.settings.customThemes[0].preview.borderWidth == SettingsGeometryLimits.maxBorderWidth)
        #expect(loaded.settings.excludedBundleIDs == old.excludedBundleIDs)
        #expect(try await store.importSettings(from: file).settings == loaded.settings)
        #expect(await store.load().repairBackup == nil)
    }

    @Test func anImportedRingMustReachEachLayoutIconBeforePointing() throws {
        var settings = TesseraSettings.defaults
        settings.ring.radius = 150
        settings.ring.flickDistance = 90
        #expect(throws: SettingsError.self) { try SettingsValidation.validate(settings) }
        let fixed = SettingsValidation.repair(settings)
        #expect(!fixed.repairs.isEmpty)
        try SettingsValidation.validate(fixed.settings)
        let ring = fixed.settings.ring
        let engine = SelectionEngine(ring: ring)
        for (i, action) in ring.wedges.enumerated() {
            let angle = Double(i) * .pi / 4
            let cursor = CGPoint(x: sin(angle) * ring.radius, y: cos(angle) * ring.radius)
            #expect(engine.select(origin: .zero, cursor: cursor, displays: [], anchor: nil) == .wedge(index: i, action: action))
        }
        settings.ring.flickDistance = settings.ring.outerRadius
        #expect(SettingsValidation.repair(settings).settings == settings)
    }
}
