import Testing
@testable import TesseraCore

/// Plain words and refusals ("don’t…") people type, which used to find nothing or the wrong setting (PRO-178).
@Suite struct SettingsSearchPhrasingTests {
    private func ids(_ query: String) -> [String] { SettingsSearch.results(for: query).map(\.id) }

    @Test(arguments: [
        ("halves", "ring/Directions"),
        ("left half", "ring/Directions"),
        ("quarters", "ring/Directions"),
        ("focus", "general/Snap Front Window submenu"),
        ("sound", "motion/Announce the selection with VoiceOver"),
        ("don't tile this app", "excludedApps/Never auto-tile"),
        ("don’t tile this app", "excludedApps/Never auto-tile"),
        ("I don't want the ring", "overlay/Show the ring"),
        ("I don’t want the ring", "overlay/Show the ring"),
        ("hide the ring", "overlay/Show the ring"),
        ("turn off the ring", "overlay/Show the ring"),
    ])
    func findsTheSettingMeant(query: String, expected: String) {
        #expect(ids(query).first == expected, "\(query) → \(ids(query).prefix(4))")
    }

    @Test func mouseFindsTheRingGestures() {
        let found = ids("mouse")
        #expect(found.contains("ring/Directions: flick towards a layout"), "\(found)")
        #expect(found.contains("ring/Scroll while holding to change the column count"))
        #expect(found.allSatisfy { $0.hasPrefix("ring/") }, "\(found)")
    }

    /// "sound" is spelt correctly, so it is not a typo of "round".
    @Test func aWordTheCatalogueKnowsIsNotATypo() {
        #expect(!ids("sound").contains("preview/Corner radius"))
        #expect(ids("rond").contains("preview/Corner radius"), "a real typo is still forgiven")
    }
}
