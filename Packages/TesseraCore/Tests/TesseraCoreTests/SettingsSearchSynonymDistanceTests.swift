import Testing
@testable import TesseraCore

@Suite struct SettingsSearchSynonymDistanceTests {
    /// Correctly spelt words of different groups that look alike never match each other.
    @Test func synonymsOfOtherGroupsStayApart() {
        #expect(SettingsSearch.match("guide", "glide") == 0 && SettingsSearch.match("glide", "guide") == 0)
        #expect(!SettingsSearch.results(for: "guide").contains { $0.title == "Transition speed" })
        for group in SettingsSearch.synonyms {
            for typed in group {
                for other in SettingsSearch.synonyms where other[0] != group[0] {
                    for word in other where !word.hasPrefix(typed) && !(word.count >= 4 && typed.hasPrefix(word)) {
                        #expect(SettingsSearch.match(typed, word) == 0, "\(typed) ≈ \(word)")
                    }
                }
            }
        }
    }

    /// A misspelt group head finds the group's other words, even when their length differs from it.
    @Test func misspeltHeadMatchesAliasesOfAnotherLength() {
        #expect(SettingsSearch.match("appearnce", "theme") == 0.75)
        #expect(SettingsSearch.match("lunch", "startup") == 0.75)
        #expect(SettingsSearch.match("mesage", "hud") == 0.75)
        #expect(SettingsSearch.match("paddng", "edge") == 0.75)
        // Too far from the head is still no match.
        #expect(SettingsSearch.match("apparatus", "theme") == 0)
        // A synthetic entry whose only path to the query is the canonical head, so no title can mask a miss.
        let entry = SettingsEntry("synthetic", "Look", "Night mode", ["dark"])
        #expect(SettingsSearch.results(for: "appearnce", in: [entry]).map(\.id) == [entry.id])
        #expect(SettingsSearch.results(for: "guide", in: [SettingsEntry("synthetic", "Look", "Glide", [])]).isEmpty)
    }
}
