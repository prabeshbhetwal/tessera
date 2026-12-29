import Foundation
import Testing
@testable import TesseraCore

@Suite struct SettingsSearchTests {
    private func top(_ query: String) -> String? { SettingsSearch.results(for: query).first?.id }

    @Test(arguments: [
        ("remove the gap between tiled apps", "displays/Gap"),
        ("no space between windows", "displays/Gap"),
        ("spacing", "displays/Gap"),
        ("gutter", "displays/Gap"),
        ("gpa", "displays/Gap"),
        ("paddng", "displays/Padding"),
        ("pad", "displays/Padding"),
        ("margin around the screen edge", "displays/Padding"),
        ("open when my mac starts", "general/Launch at login"),
        ("launch on startup", "general/Launch at login"),
        ("keep settings on top", "general/Keep Settings on top"),
        ("floating settings window", "general/Keep Settings on top"),
        ("accessibility", "general/Accessibility"),
        ("screen recording", "preview/Screen Recording"),
        ("check for updates", "updates/Check Now"),
        ("dark mode", "overlay/Appearance"),
        ("hide menu bar icon", "general/Show the menu bar icon"),
        ("beta", "updates/Include beta versions"),
        ("auto update", "updates/Check for updates automatically"),
        ("how fast windows move", "motion/Speed"),
        ("animation speed", "motion/Speed"),
        ("turn off tessera in one app", "excludedApps/Apps"),
        ("keyboard shortcuts", "shortcuts/Add Shortcut"),
        ("turn global hotkeys off", "shortcuts/Enable global shortcuts"),
        ("ring size", "ring/Radius"),
        ("colour of the ring", "overlay/Ring"),
        ("color of the ring", "overlay/Ring"),
        ("preview transparency", "preview/Fill opacity"),
        ("rounded corners", "preview/Corner radius"),
        ("how many columns", "displays/Columns"),
        ("last window ultrawide", "displays/When one window remains"),
        ("learn manual moves and resizes", "displays/Learn manual moves and resizes"),
        ("apply when opening alone", "displays/Apply when opening alone"),
        ("trigger keys", "ring/Chord"),
        ("invisible ring", "overlay/Show the ring"),
        ("gap on other monitors", "displays/New displays gap"),
        ("smart search", "general/Apple Intelligence search"),
        ("allow url automation", "automation/Allow URL automation"),
        ("animate ring selection", "motion/Animate Ring selection"),
        ("announce the selection with VoiceOver", "motion/Announce the selection with VoiceOver"),
        ("navigate the open ring with the keyboard", "ring/Navigate the open ring with the keyboard"),
        ("export settings", "automation/Export settings…"),
        ("forget learned splits", "splits/Forget All…"),
    ])
    func findsTheSettingMeant(query: String, expected: String) {
        #expect(top(query) == expected, "\(query) → \(SettingsSearch.results(for: query).prefix(3).map(\.id))")
    }

    @Test func findsCoveredWindowTilingPreference() {
        #expect(top("include covered windows when tiling") == "splits/Include covered windows when tiling")
        #expect(top("new window won't fit in a row") == "splits/When a new window won’t fit in a row")
        #expect(top("snap back immediately rollback") == "splits/Snap back immediately when a layout won’t fit")
    }

    @Test func findsSnapBalancingAndNeverAutoTileSettings() {
        #expect(top("rebalance neighbours after snapping") == "splits/Rebalance neighbours after snapping")
        #expect(top("rebalance on tiled displays") == "splits/Rebalance on")
        #expect(top("learn splits from ring snaps") == "splits/Learn splits from Ring and shortcut snaps")
        #expect(top("when a corner window closes") == "splits/When a corner window closes")
        #expect(top("never auto-tile dictation") == "excludedApps/Never auto-tile")
    }

    @Test func emptyAndNonsenseFindNothing() {
        #expect(SettingsSearch.results(for: "").isEmpty)
        #expect(SettingsSearch.results(for: "   ").isEmpty)
        #expect(SettingsSearch.results(for: "xqzv").isEmpty)
        #expect(SettingsSearch.results(for: "banana smoothie").isEmpty)
    }

    @Test func resetFindsEveryPanesRestoreDefaults() {
        let panes = Set(SettingsSearch.results(for: "reset", limit: 20).filter { $0.title == "Restore Defaults" }.map(\.pane))
        #expect(panes == SettingsCatalogTests.resetPanes)
    }

    @Test func ignoresCaseAccentsAndPunctuation() {
        #expect(top("GAP!") == "displays/Gap")
        #expect(top("Thíckness") == "ring/Thickness")
    }

    @Test func distanceCountsAdjacentSwapsAsOne() {
        #expect(SettingsSearch.distance("gap", "gpa") == 1)
        #expect(SettingsSearch.distance("padding", "paddng") == 1)
        #expect(SettingsSearch.distance("", "abc") == 3)
    }

    @Test func boundedDistanceAgreesWithinItsLimit() {
        for (a, b) in [("padding", "paddng"), ("gap", "gpa"), ("behaviour", "behavoiur"), ("snap", "display")] {
            let full = SettingsSearch.distance(a, b)
            for limit in 0...3 {
                #expect(SettingsSearch.distance(Array(a), Array(b), limit: limit) == min(full, limit + 1))
            }
        }
    }

    /// "help" means tip, but a correctly spelt synonym is not a typo of "top".
    @Test func synonymsDoNotFuzzyMatchOtherGroups() {
        let ids = SettingsSearch.results(for: "help").map(\.id)
        #expect(!ids.contains("general/Keep Settings on top") && !ids.contains("ring/Top band"))
        #expect(SettingsSearch.match("help", "top") == 0 && SettingsSearch.match("hint", "top") == 0)
        #expect(SettingsSearch.match("help", "tip") == 0.92)
        // A typo of a synonym still finds its group.
        #expect(SettingsSearch.match("lunch", "login") == 0.75)
        #expect(SettingsSearch.results(for: "guttre").first?.id == "displays/Gap")
    }

    @Test func entryIDsAreUnique() {
        let ids = SettingsCatalog.entries.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func singularPreservesInvariantWordsAndEsPlurals() {
        #expect(SettingsSearch.tokens("always macOS series") == ["always", "macos", "series"])
        #expect(SettingsSearch.tokens("switches boxes") == ["switch", "box"])
    }

}

/// Core tests read the native view declarations so routes can be checked without starting the app.
@Suite struct SettingsCatalogTests {
    fileprivate static let resetPanes: Set<String> = [
        "general", "ring", "shortcuts", "cycles", "displays", "splits", "excludedApps",
        "overlay", "preview", "motion", "updates",
    ]

    private static let groups: [(key: String, title: String?, panes: [String])] = [
        ("app", nil, ["general"]),
        ("controls", "Controls", ["ring", "shortcuts", "cycles"]),
        ("windows", "Windows", ["displays", "splits", "excludedApps"]),
        ("look", "Presentation", ["overlay", "preview", "motion"]),
        ("system", "System", ["updates", "automation"]),
    ]

    private static let uiSources: [String: String] = {
        let ui = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Tessera/UI")
        let files = (try? FileManager.default.contentsOfDirectory(at: ui, includingPropertiesForKeys: nil)) ?? []
        return Dictionary(uniqueKeysWithValues: files.filter { $0.pathExtension == "swift" }.compactMap { file in
            guard let contents = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            let code = contents.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            return (file.lastPathComponent, code)
        })
    }()

    @Test func panesGroupsAndRoutesAgreeWithTheCatalog() throws {
        let sidebar = try #require(Self.uiSources["SettingsPane.swift"])
        let groupsDeclaration = sidebar.components(separatedBy: "enum SettingsGroup")
        #expect(groupsDeclaration.count == 2)
        let paneSource = try #require(groupsDeclaration.first)
        let panes = Self.enumCases(in: paneSource)
        #expect(panes == Self.groups.flatMap(\.panes) + ["about"])
        #expect(Set(SettingsCatalog.entries.map(\.pane)) == Set(panes))
        #expect(Set(try Self.paneRoutes().keys) == Set(panes))

        let groupSource = try #require(groupsDeclaration.last)
        #expect(Self.enumCases(in: groupSource) == Self.groups.map(\.key))
        let memberships = Self.captures(#"case \.(\w+):\s*\[([.\w,\s]+)\]"#, in: groupSource)
        let headings = Self.captures(#"case \.(\w+): (nil|"[^"]+")"#, in: groupSource)
        #expect(memberships.count == Self.groups.count && headings.count == Self.groups.count)
        for group in Self.groups {
            let members = memberships.first { $0[0] == group.key }?[1] ?? ""
            #expect(Self.captures(#"\.(\w+)"#, in: members).map { $0[0] } == group.panes, "Sidebar order in \(group.key)")
            let expectedHeading = group.title.map { "\"\($0)\"" } ?? "nil"
            #expect(headings.first { $0[0] == group.key }?[1] == expectedHeading)
        }
    }

    @Test func splitSearchUsesTheNativeSectionHeadings() throws {
        let files = ["SplitsPane.swift", "NamedLayoutsSection.swift", "RestoreDeskSection.swift"]
        let source = try files.map { try #require(Self.uiSources[$0]) }.joined(separator: "\n")
        let headings = Self.captures(#"\}\s*header:\s*\{\s*(?:Text|InfoHeader)\("([^"]+)""#, in: source).map { $0[0] }
        #expect(headings == ["Automatic tiling", "Swapping windows", "Closing and opening windows", "Layout recovery", "Restoring a split", "Learned splits",
                             "Named layouts", "Restore My Desk"])
        let searchSections = SettingsCatalog.entries.filter { $0.pane == "splits" && !$0.section.isEmpty }.map(\.section)
        #expect(Set(searchSections) == Set(headings))
    }

    @Test func anchorsAndResetsBelongToTheirPaneViews() throws {
        let views = try Self.paneSources()
        let anchors = views.mapValues(Self.anchors)
        for entry in SettingsCatalog.entries {
            guard let anchor = entry.anchor else { continue }
            #expect(anchors[entry.pane]?.contains(anchor) == true, "Missing anchor \(entry.id) in its pane")
        }
        let catalogResetPanes = Set(SettingsCatalog.entries.filter { $0.anchor == "Restore Defaults" }.map(\.pane))
        let uiResetPanes = Set(anchors.filter { $0.value.contains("Restore Defaults") }.keys)
        #expect(catalogResetPanes == Self.resetPanes)
        #expect(uiResetPanes == Self.resetPanes)
    }

    @Test func quickTogglesMatchCatalogAndNativeBindings() throws {
        let source = try #require(Self.uiSources["SearchQuickToggles.swift"])
        let quickToggles = Self.captures(#"(?m)^\s*"([^"]+)"\s*:\s*Switch\(path:\s*\\\.([\w.]+)"#, in: source)
        #expect(!quickToggles.isEmpty)
        #expect(Set(quickToggles.map { $0[0] }).count == quickToggles.count)
        #expect(quickToggles.contains(["general/Keep Settings on top", "keepsSettingsOnTop"]))

        let views = try Self.paneSources()
        let anchorsByPane = views.mapValues(Self.anchors)
        let bindingsByPane = views.mapValues(Self.toggleBindings)
        let catalog = Dictionary(SettingsCatalog.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        #expect(catalog["general/Keep Settings on top"]?.section == "Settings window")
        for quick in quickToggles {
            let entry = try #require(catalog[quick[0]], "Unknown quick-toggle ID \(quick[0])")
            let anchor = try #require(entry.anchor)
            #expect(anchorsByPane[entry.pane]?.contains(anchor) == true, "Quick-toggle anchor \(entry.id) is outside its pane")
            let nativePath = quick[1] == "ring.pointing" ? "model.pointing" : quick[1]
            #expect(bindingsByPane[entry.pane]?.contains(nativePath) == true, "No native toggle for \(entry.id) bound to \(nativePath)")
        }
    }

    @Test func anchorMatcherRespectsExplicitAndConditionalTags() {
        let example = #"""
            SliderRow(title: "Gap", value: binding(\.gap), range: 0...40, anchor: "New displays gap")
            StepperRow(title: "Columns", value: binding(\.columns), range: 1...8, anchor: nil)
            SliderRow(title: "Padding", value: binding(\.padding), range: 0...40)
            LabeledContent("Override", value: label).settingAnchor(tagged ? "Display profile" : nil)
            """#
        #expect(Self.anchors(in: [example]) == ["New displays gap", "Padding", "Display profile"])
    }

    private static func enumCases(in source: String) -> [String] {
        captures(#"(?m)^[ \t]+case[ \t]+(\w+(?:[ \t]*,[ \t]*\w+)*)[ \t]*$"#, in: source)
            .flatMap { $0[0].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
    }

    private static func paneRoutes() throws -> [String: String] {
        let settings = try #require(uiSources["SettingsView.swift"])
        let switchBody = try #require(captures(#"(?ms)switch navigation\.pane \{(.*?)^        \}"#, in: settings).first?.first)
        let routes = captures(#"case \.(\w+):\s*(\w+)\("#, in: switchBody)
        let byPane = Dictionary(routes.map { ($0[0], $0[1]) }, uniquingKeysWith: { first, _ in first })
        #expect(routes.count == byPane.count)
        return byPane
    }

    private static func paneSources() throws -> [String: [String]] {
        let definitions = uiSources.values.flatMap {
            captures(#"(?ms)^(?:private )?struct (\w+)[^\n{]*:[^\n{]*\bView\b[^\n{]*\{(.*?)^\}"#, in: $0)
        }
        let views = Dictionary(definitions.map { ($0[0], $0[1]) }, uniquingKeysWith: { first, _ in first })
        var result: [String: [String]] = [:]
        for (pane, route) in try paneRoutes() {
            _ = try #require(views[route], "Missing native view for \(pane)")
            var pending = [route]
            var visited = Set<String>()
            var bodies: [String] = []
            while let name = pending.popLast() {
                guard visited.insert(name).inserted, let view = views[name] else { continue }
                bodies.append(view)
                pending += captures(#"\b([A-Z]\w*)\s*[({]"#, in: view).map { $0[0] }
            }
            result[pane] = bodies
        }
        return result
    }

    /// A static anchor can be a literal or a literal selected by a Boolean, with nil omitting the tag.
    private static let anchorExpression = #"(?:\b\w+(?:\.\w+)*\s*\?\s*)?"([^"\n]+)"(?:\s*:\s*nil)?"#

    private static func anchors(in views: [String]) -> Set<String> {
        Set(views.flatMap { source -> [String] in
            var names = captures(#"\bsettingAnchor\(\s*"# + anchorExpression + #"\s*\)"#, in: source).map { $0[0] }
            for call in calls(named: #"(?:SliderRow|StepperRow)"#, in: source) {
                let pattern = #"\banchor:\s*"#
                if call.range(of: pattern, options: .regularExpression) != nil {
                    names += captures(pattern + anchorExpression, in: call).map { $0[0] }
                } else {
                    names += captures(#"^\s*title:\s*"([^"\n]+)""#, in: call).map { $0[0] }
                }
            }
            return names
        })
    }

    private static func toggleBindings(in views: [String]) -> Set<String> {
        Set(views.flatMap { source -> [String] in
            let aliases = captures(#"\blet (\w+)\s*=\s*\$model\.settings\.([\w.]+)"#, in: source)
            let prefixes = Dictionary(aliases.map { ($0[0], $0[1] + ".") }, uniquingKeysWith: { first, _ in first })
            return calls(named: "Toggle", in: source).flatMap { call in
                captures(#"\bisOn:\s*(\$model\.settings|\$model|\w+)\.([\w.]+)"#, in: call).compactMap { parts -> String? in
                    if parts[0] == "$model.settings" { return parts[1] }
                    if parts[0] == "$model" { return "model." + parts[1] }
                    return prefixes[parts[0]].map { $0 + parts[1] }
                }
            }
        })
    }

    /// Keeps each initializer separate, including nested expressions such as a binding or number format.
    private static func calls(named pattern: String, in source: String) -> [String] {
        let starts = try? NSRegularExpression(pattern: #"\b"# + pattern + #"\s*\("#)
        return (starts?.matches(in: source, range: NSRange(source.startIndex..., in: source)) ?? []).compactMap { match in
            guard let start = Range(match.range, in: source)?.upperBound else { return nil }
            var depth = 1
            var inString = false
            var escaped = false
            for index in source[start...].indices {
                let character = source[index]
                if inString {
                    if escaped { escaped = false }
                    else if character == "\\" { escaped = true }
                    else if character == "\"" { inString = false }
                } else {
                    if character == "\"" { inString = true }
                    if character == "(" { depth += 1 }
                    if character == ")" { depth -= 1 }
                    if depth == 0 { return String(source[start..<index]) }
                }
            }
            return nil
        }
    }

    private static func captures(_ pattern: String, in source: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).map { match in
            (1..<match.numberOfRanges).compactMap {
                Range(match.range(at: $0), in: source).map { String(source[$0]) }
            }
        }
    }
}
