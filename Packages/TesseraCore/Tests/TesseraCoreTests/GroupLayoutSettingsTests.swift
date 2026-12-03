import Foundation
import Testing

@testable import TesseraCore

@Suite struct GroupLayoutSettingsTests {
    @Test(arguments: [1, 2]) func legacyOverridesKeepTheirGridAndAutomaticGroupLayout(schema: Int) throws {
        var settings = TesseraSettings.defaults
        settings.schemaVersion = schema
        let profile = DisplayProfile(columns: 4, gap: 12, padding: 14, isUserOverride: true)
        settings.displayOverrides["landscape"] = profile

        let decoded = try SettingsStore.decode(JSONEncoder().encode(settings))
        #expect(decoded.migratedFrom == (schema == 1 ? 1 : nil))
        #expect(decoded.settings.displayOverrides["landscape"] == profile)
        #expect(decoded.settings.displayOverrides["landscape"]?.groupLayout == nil)
        #expect(decoded.repairs.isEmpty)
        #expect(GroupLayoutSettings.defaults == GroupLayoutSettings(
            preference: .automatic, minimumTileWidth: 640, minimumTileHeight: 400,
            maximumColumns: 8, maximumRows: 3, fullHeightSide: .automatic))
    }

    @Test func partialSettingsGetDefaultsAndSurviveAStoreRoundTrip() throws {
        let decoded = try SettingsStore.decode(data(groupLayout: ["preference": "preferGrid", "maximumRows": 4]))
        let profile = try #require(decoded.settings.displayOverrides["landscape"])
        #expect(profile.groupLayout == GroupLayoutSettings(preference: .preferGrid, maximumRows: 4))
        #expect(profile.columns == 4 && profile.gap == 12 && profile.padding == 14)
        #expect(decoded.repairs.isEmpty && decoded.migratedFrom == nil)

        let reopened = try SettingsStore.decode(JSONEncoder().encode(decoded.settings))
        #expect(reopened.settings == decoded.settings && reopened.repairs.isEmpty)
    }

    @Test func unreadableFieldsAreRepairedWithoutDroppingTheDisplay() throws {
        let input: [String: Any] = ["preference": "unknown-layout", "minimumTileWidth": "wide",
                                    "maximumColumns": 5, "fullHeightSide": "right"]
        let decoded = try SettingsStore.decode(data(groupLayout: input))
        let profile = try #require(decoded.settings.displayOverrides["landscape"])
        #expect(profile.groupLayout == GroupLayoutSettings(maximumColumns: 5, fullHeightSide: .right))
        #expect(profile.columns == 4 && profile.gap == 12 && profile.padding == 14)
        #expect(decoded.repairs.count == 2)
        #expect(decoded.repairs.contains { $0.contains("group layout preference") })
        #expect(decoded.repairs.contains { $0.contains("minimum tile width") })

        let unreadable = try SettingsStore.decode(data(groupLayout: "not an object"))
        #expect(unreadable.settings.displayOverrides["landscape"] ==
                DisplayProfile(columns: 4, gap: 12, padding: 14, isUserOverride: true, groupLayout: .defaults))
        #expect(unreadable.repairs.count == 1)
    }

    @Test func loadClampsEachBoundThatSavingEnforces() throws {
        let invalid = GroupLayoutSettings(preference: .sideBySide, minimumTileWidth: 0, minimumTileHeight: 9_000,
                                          maximumColumns: 17, maximumRows: -1, fullHeightSide: .left)
        var settings = TesseraSettings.defaults
        settings.displayOverrides["landscape"] = DisplayProfile(columns: 4, groupLayout: invalid)
        #expect(throws: SettingsError.self) { try SettingsValidation.validate(settings) }

        let imported = try SettingsStore.decode(JSONEncoder().encode(settings))
        #expect(imported.repairs.count == 4)
        #expect(imported.settings.displayOverrides["landscape"]?.groupLayout == GroupLayoutSettings(
            preference: .sideBySide, minimumTileWidth: GroupLayoutSettings.tileWidthRange.lowerBound,
            minimumTileHeight: GroupLayoutSettings.tileHeightRange.upperBound,
            maximumColumns: GroupLayoutSettings.columnsRange.upperBound,
            maximumRows: GroupLayoutSettings.rowsRange.lowerBound, fullHeightSide: .left))
        try SettingsValidation.validate(imported.settings)
    }

    private func data(groupLayout: Any) throws -> Data {
        let profile: [String: Any] = ["columns": 4, "gap": 12, "padding": 14, "isUserOverride": true, "groupLayout": groupLayout]
        let bytes = try JSONEncoder().encode(TesseraSettings.defaults)
        var object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        object["displayOverrides"] = ["landscape": profile]
        return try JSONSerialization.data(withJSONObject: object)
    }
}
