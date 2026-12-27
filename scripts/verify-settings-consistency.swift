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
    let direct = SettingsDirectMatches.results(for: "Maximise", hotkeys: settings.hotkeys)
    try require(direct.first?.pane == "shortcuts" && direct.first?.title == "Maximise", "Could not find Maximise")
    try require(SettingsDirectMatches.results(for: "Ring", hotkeys: settings.hotkeys).first?.pane == "ring",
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
    try verifySettingsEdits(in: output)
    try verifyMiniatureRingCaption(in: output)
    print("PASS sidebar stability, editor widths, preview shortcut and direct search actions")
}

@MainActor
private func verifySettingsEdits(in output: URL) throws {
    let added = SettingsFixture(.shortcuts, appearance: .aqua)
    defer { added.window.close() }
    let initial = try added.window.bitmap()
    let original = added.model.settings.hotkeys
    added.navigation.addShortcut(to: added.model)
    guard let binding = added.model.settings.hotkeys.last else { throw FixtureFailure(detail: "Missing new shortcut") }
    try require(added.model.settings.hotkeys.dropLast().elementsEqual(original) &&
                added.navigation.newShortcutID == binding.id &&
                added.navigation.highlight == "shortcuts/\(SettingsNavigation.shortcutAnchor(binding.id))",
                "Add Shortcut changed the binding order or targeted the wrong recorder")
    _ = try added.window.bitmap(after: 0.65)
    let revealed = try added.capture("new-shortcut", in: output)
    try verifyPixelChange(from: initial, to: revealed, horizontalRegion: 0.25..<0.89,
                          description: "Add Shortcut reveals the new recorder")
    added.navigation.addShortcut(to: added.model)
    try require(added.navigation.newShortcutID != binding.id &&
                added.navigation.newShortcutID == added.model.settings.hotkeys.last?.id &&
                added.model.settings.hotkeys.dropLast().elementsEqual(original + [binding]),
                "A second addition lost the first shortcut or did not select the newest recorder")
    added.navigation.pane = .general
    try require(added.navigation.newShortcutID == nil, "The temporary editor position survived leaving Shortcuts")
    let preview = SettingsFixture(.preview, appearance: .aqua, size: CGSize(width: 805, height: 740))
    defer { preview.window.close() }
    preview.model.settings.preview.style = .appIcon
    preview.model.settings.preview.labelPosition = .center
    _ = try preview.capture("icon-centred", in: output)
    preview.model.settings.preview.labelShowsSize = false
    preview.model.settings.preview.labelShowsSlot = false
    let position = SettingsCatalog.entries.first { $0.id == "preview/Position" }
    let sample = VisualSettingExamples.window(for: position, pane: .preview, settings: preview.model.settings)
    try require(!sample.theme.preview.labelShowsSlot && !sample.theme.preview.labelShowsSize,
                "An empty preview label acquired invented contents")
    preview.model.settings.preview.showNeighbours = false
    preview.model.settings.help.dimScreen = true
    preview.navigation.inspect("Position", in: "preview")
    _ = try preview.capture("label-empty", in: output)
    preview.navigation.pane = .overlay
    preview.model.settings.ring.showRing = false
    preview.model.settings.ring.directions = false
    preview.model.settings.ring.pointing = false
    preview.model.settings.ringKeyNavigation = false
    _ = try preview.window.bitmap()
    preview.navigation.inspectedEntry = nil
    _ = try preview.capture("appearance-hidden", in: output)
    preview.navigation.pane = .motion
    preview.model.settings.preview.morph = true
    preview.model.settings.preview.springResponse = 0
    preview.model.settings.preview.opacity = 0.95
    preview.model.settings.preview.borderWidth = 10
    _ = try preview.window.bitmap()
    preview.navigation.inspect("Transition speed", in: "motion")
    _ = try preview.capture("zero-duration", in: output)
    for id in ["motion/Show Tips Again", "splits/Forget All…"] {
        guard let item = SettingsCatalog.entries.first(where: { $0.id == id }) else {
            throw FixtureFailure(detail: "Missing search result for \(id)")
        }
        try require(SettingsDirectMatches.availability(item, settings: .defaults) != nil, "Missing unavailable reason for \(id)")
    }
    let cycle = SettingsFixture(.cycles, appearance: .aqua, size: CGSize(width: 760, height: 740))
    defer { cycle.window.close() }
    cycle.model.settings.cycles[0].steps = [.span(columns: -16 ... -12, band: .bottom)]
    _ = try cycle.capture("long-cycle", in: output)
    print("PASS shortcut reveal, empty label and unavailable search action checks")
}

@MainActor
private func verifyMiniatureRingCaption(in output: URL) throws {
    let narrowDocked = SettingsLayout(size: CGSize(width: 760, height: 740), fittedSidebar: 180, prefersCompact: false,
                                      rememberedSidebar: 0, hasLivePreview: true)
    let defaultDocked = SettingsLayout(size: CGSize(width: SettingsView.width, height: SettingsView.height),
                                       fittedSidebar: 180, prefersCompact: false, rememberedSidebar: 0, hasLivePreview: true)
    let ring = RingSettings.default
    let previewWidths = [narrowDocked.previewWidth, defaultDocked.previewWidth]
    for previewWidth in previewWidths {
        let cardWidth = (previewWidth - 32 - 8) / 2
        let size = CGSize(width: cardWidth, height: 171)
        let metrics = SettingsRingPreview.CaptionMetrics(for: size)
        let textWidth = size.width - SettingsRingPreview.outerPadding * 2 - metrics.horizontalPadding * 2
        try require(textWidth > 0, "Miniature Ring caption had no room for text at \(Int(previewWidth)) pt")
        let hintFont = NSFont.systemFont(ofSize: metrics.hintSize)
        let titleFont = NSFont.systemFont(ofSize: metrics.titleSize, weight: .semibold)
        for action in WindowAction.allCases {
            let feedback = RingFeedback.make(selection: .wedge(index: 0, action: action), ring: ring,
                                             keyboard: false, keyboardEnabled: true, tapToTile: false, cancelling: false)
            try require(fitsWithoutTruncation(feedback.hint, font: hintFont, width: textWidth, maxLines: 1),
                        "Miniature Ring hint '\(feedback.hint)' truncated at \(Int(cardWidth)) pt card width")
            try require(fitsWithoutTruncation(feedback.title, font: titleFont, width: textWidth, maxLines: metrics.titleLineLimit),
                        "Miniature Ring title '\(feedback.title)' truncated at \(Int(cardWidth)) pt card width")
        }
    }

    let fullMetrics = SettingsRingPreview.CaptionMetrics(for: CGSize(width: narrowDocked.previewWidth - 32, height: 195))
    try require(fullMetrics.titleSize == 13 && fullMetrics.hintSize == 11 && fullMetrics.horizontalPadding == 12,
                "Full-width Ring preview lost its standard caption metrics")

    for (name, appearance, direction, compact, width, height) in [
        ("motion-ring-reduced-narrow-light", NSAppearance.Name.aqua, 2, false, narrowDocked.previewWidth, CGFloat(320)),
        ("motion-ring-reduced-narrow-dark", NSAppearance.Name.darkAqua, 2, false, narrowDocked.previewWidth, CGFloat(320)),
        ("motion-ring-reduced-quarters-narrow-light", NSAppearance.Name.aqua, 3, false, narrowDocked.previewWidth, CGFloat(320)),
        ("motion-ring-reduced-drawer-light", NSAppearance.Name.aqua, 2, true, CGFloat(380), CGFloat(200)),
    ] {
        let padding: CGFloat = compact ? 10 : 16
        let view = MotionDemo(settings: .defaults, entry: nil, direction: direction, compact: compact,
                              playbackEnabled: false, reduceMotionOverride: true)
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .controlBackgroundColor))
        let window = FixtureWindow.holding(view, size: CGSize(width: width, height: height), appearance: appearance)
        defer { window.close() }
        let bitmap = try window.bitmap(after: 0.12, includingChrome: false)
        try writeBitmap(bitmap, named: name, in: output)
    }
    print("PASS miniature Ring captions fit without truncation at narrow and default Reduce Motion widths")
}

private func fitsWithoutTruncation(_ text: String, font: NSFont, width: CGFloat, maxLines: Int) -> Bool {
    let storage = NSTextStorage(string: text, attributes: [.font: font])
    let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    container.maximumNumberOfLines = maxLines
    container.lineBreakMode = .byTruncatingTail
    let manager = NSLayoutManager()
    manager.addTextContainer(container)
    storage.addLayoutManager(manager)
    manager.ensureLayout(for: container)
    let glyphs = manager.glyphRange(for: container)
    guard glyphs.location == 0, glyphs.length == manager.numberOfGlyphs else { return false }
    guard glyphs.length > 0 else { return true }
    return manager.truncatedGlyphRange(inLineFragmentForGlyphAt: glyphs.length - 1).location == NSNotFound
}
