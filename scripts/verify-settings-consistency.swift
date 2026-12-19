import AppKit
import SwiftUI
import TesseraCore

@MainActor
func verifySettingsConsistency(in output: URL) throws {
    for width in [760, 805, 826, 875, 925, 1100] {
        let size = CGSize(width: CGFloat(width), height: 740)
        for remembered in [CGFloat(0), 280] {
            let simple = SettingsLayout(size: size, fittedSidebar: 180, prefersCompact: false,
                                        rememberedSidebar: remembered, hasLivePreview: false)
            let visual = SettingsLayout(size: size, fittedSidebar: 180, prefersCompact: false,
                                        rememberedSidebar: remembered, hasLivePreview: true)
            try require(simple.sidebarWidth == visual.sidebarWidth && visual.paneWidth >= 412,
                        "Pane switch moved the sidebar or squeezed the editor at \(width)")
        }
        if width <= 875 {
            for pane in [SettingsPane.cycles, .motion, .preview] {
                let fixture = SettingsFixture(pane, appearance: .aqua, size: size)
                defer { fixture.window.close() }
                _ = try fixture.capture("fit-\(pane.key)-\(width)", in: output)
            }
        }
    }
    let fixture = SettingsFixture(.preview, appearance: .aqua)
    defer { fixture.window.close() }
    let before = try fixture.window.bitmap()
    try require(fixture.shortcut("p", code: 35, modifiers: [.command, .option]), "Docked preview shortcut missing")
    let hidden = try fixture.window.bitmap()
    try verifyPixelChange(from: before, to: hidden, horizontalRegion: 0.76..<0.98, description: "Hide docked preview")
    try require(fixture.shortcut("p", code: 35, modifiers: [.command, .option]), "Cannot restore preview")
    let settings = fixture.model.settings
    let direct = SettingsDirectMatches.results(for: "Maximise", settings: settings)
    try require(direct.first?.pane == "shortcuts" && direct.first?.title == "Maximise", "Could not find Maximise")
    try require(SettingsDirectMatches.results(for: "Ring", settings: settings).first?.pane == "ring",
                "Ring did not open its pane")
    for (query, pane, anchor) in [("Ring", "ring", nil as String?), ("Maximise", "shortcuts", direct.first?.anchor),
                                  ("Accessibility", "general", "Accessibility"), ("Screen Recording", "preview", "Screen Recording"),
                                  ("Check for Updates", "updates", "Check Now")] {
        fixture.navigation.query = query
        fixture.navigation.resultsOpen = true
        _ = try fixture.capture("search-\(pane)", in: output)
        fixture.navigation.pressSearchKey(.open)
        _ = try fixture.window.bitmap()
        try require(fixture.navigation.pane.key == pane && fixture.navigation.highlight == anchor.map { "\(pane)/\($0)" },
                    "Return missed the active result for \(query)")
    }
    let old = fixture.model.settings.splitRestoresOrder
    fixture.navigation.query = "Restore last order"
    fixture.navigation.resultsOpen = true
    _ = try fixture.window.bitmap()
    fixture.navigation.pressSearchKey(.flip)
    _ = try fixture.window.bitmap()
    try require(fixture.model.settings.splitRestoresOrder != old, "Option–Return missed Restore last order")
    fixture.navigation.closeResults()
    let split = SettingsFixture(.splits, appearance: .aqua, size: CGSize(width: 826, height: 740))
    defer { split.window.close() }
    for anchor in ["When a window is minimised", "Wait before tiling a new app", "Snap back immediately when a layout won’t fit"] {
        guard let entry = SettingsCatalog.entries.first(where: { $0.id == "splits/\(anchor)" }) else {
            throw FixtureFailure(detail: "Missing split topic")
        }
        split.navigation.reveal(entry)
        _ = try split.window.bitmap(after: 0.55)
        _ = try split.capture("split-\(anchor.prefix(4))", in: output)
    }
    print("PASS sidebar stability, editor widths, preview shortcut and direct search actions")
}
