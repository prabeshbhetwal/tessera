import AppKit
import TesseraCore

@MainActor
func verifyVisualExamples(in output: URL) throws {
    let gap = SettingsFixture(.displays, appearance: .aqua)
    defer { gap.window.close() }
    gap.navigation.inspect("New displays gap", in: "displays")
    gap.model.settings.defaultGap = 0
    let gapBefore = try gap.capture("display-gap-zero", in: output)
    gap.model.settings.defaultGap = 40
    let gapAfter = try gap.capture("display-gap-forty", in: output)
    try require(gap.navigation.inspectedEntry?.id == "displays/New displays gap", "Display gap lost its example")
    try changedArtwork(gapBefore, gapAfter, topic: "Display gap close-up")

    gap.navigation.inspect("Minimum portrait row height", in: "displays")
    let portraitBefore = try gap.capture("display-portrait-rows-before", in: output)
    gap.model.settings.sizing.minRowHeight = 1200
    let portraitAfter = try gap.capture("display-portrait-rows-after", in: output)
    try changedArtwork(portraitBefore, portraitAfter, topic: "Portrait row-height example on a landscape display")
    try verifyGroupTilingPreview(in: output)

    let feedback = SettingsFixture(.motion, appearance: .aqua)
    defer { feedback.window.close() }
    feedback.navigation.inspect("Stays for", in: "motion")
    feedback.model.settings.hudSeconds = 0.5
    let quick = try feedback.capture("feedback-short-duration", in: output)
    feedback.model.settings.hudSeconds = 5
    let slow = try feedback.capture("feedback-long-duration", in: output)
    try changedArtwork(quick, slow, topic: "Feedback duration scale")

    let keep = SplitOrderSample.frames(restoresOrder: false, gapPlacement: .staysInPlace)
    let follow = SplitOrderSample.frames(restoresOrder: false, gapPlacement: .followsNeighbour)
    let locked = SplitOrderSample.frames(restoresOrder: true, gapPlacement: .staysInPlace)
    try require(SplitOrderSample.gap(in: keep).map { abs($0.minX - 72) < 0.1 } == true,
                "Stays in place did not keep the interior gap in the swapped order")
    try require(SplitOrderSample.gap(in: follow).map { abs($0.minX - 120) < 0.1 } == true,
                "Follows its neighbour did not move the gap after A in the swapped order")
    try require(SplitOrderSample.gap(in: locked).map { abs($0.minX - 48) < 0.1 } == true,
                "The saved-order illustration lost its original gap")
    try require(locked == SplitOrderSample.frames(restoresOrder: true, gapPlacement: .followsNeighbour),
                "The gap example changed the saved layout when Restore last order was enabled")

    var originalOrder = TesseraSettings.defaults
    originalOrder.splitRestoresOrder = true
    let splits = SettingsFixture(.splits, appearance: .aqua, initialSettings: originalOrder)
    defer { splits.window.close() }
    splits.navigation.inspect("Empty space when order changes", in: "splits")
    _ = try splits.capture("split-gap-with-original-order", in: output)
    try require(splits.navigation.inspectedEntry?.id == "splits/Empty space when order changes", "The inactive split-gap example was displaced")
    splits.model.settings.splitGapPlacement = .followsNeighbour
    _ = try splits.capture("split-gap-stored-while-original-order-enabled", in: output)
    splits.model.settings.splitRestoresOrder = false
    _ = try splits.window.bitmap() // Apply the model notification before choosing the next example.
    splits.navigation.inspect("Empty space when order changes", in: "splits")
    let follows = try splits.capture("split-gap-follows-window", in: output)
    splits.model.settings.splitGapPlacement = .staysInPlace
    let fixed = try splits.capture("split-gap-fixed-on-screen", in: output)
    try changedArtwork(fixed, follows, topic: "Split gap policy when the current order is kept")
    try verifyCycleTeaching(in: output)
    try verifyConditionalArtwork(in: output)
    try verifySnapOutlines(in: output)
    try verifyDragSettings(in: output)
}

/// Each outline switch starts on, brings up its own Live Preview when changed, and leaves the other alone.
@MainActor
private func verifySnapOutlines(in output: URL) throws {
    for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let fixture = SettingsFixture(.preview, appearance: appearance)
        defer { fixture.window.close() }
        let start = fixture.model.settings.preview
        try require(start.showCurrentOutline && start.showNeighbourGoals, "The snap outlines don't start on")
        fixture.navigation.inspect("Outline where neighbours will move", in: "preview")
        let both = try fixture.capture("preview-outlines-both-\(name)", in: output)
        fixture.model.settings.preview.showNeighbourGoals = false
        let window = try fixture.capture("preview-outlines-window-only-\(name)", in: output)
        try require(fixture.navigation.inspectedEntry?.id == "preview/Outline where neighbours will move",
                    "Changing the neighbour outline didn't bring up its preview")
        try changedArtwork(both, window, topic: "Neighbour outline, \(name)")
        fixture.model.settings.preview.showCurrentOutline = false
        let neither = try fixture.capture("preview-outlines-none-\(name)", in: output)
        try changedArtwork(window, neither, topic: "Window outline, \(name)", countingGreys: true)
    }
}

@MainActor
private func verifyGroupTilingPreview(in output: URL) throws {
    let screen = CGRect(x: 0, y: 0, width: 2_400, height: 1_200)
    let range = SizingRule.range(for: screen.size, constants: .default)
    let profile = DisplayProfile.auto(range: range, gap: 40, padding: 20)
    let display = DisplayContext(id: DisplayID(vendor: 1, model: 2, serial: 1, uuid: nil), visibleFrame: screen,
                                 range: range, profile: profile)
    var settings = TesseraSettings.defaults
    settings.defaultGap = profile.gap
    settings.defaultPadding = profile.padding
    let fixture = SettingsFixture(.displays, appearance: .aqua, initialSettings: settings, displays: [display])
    defer { fixture.window.close() }

    fixture.navigation.inspect("When one window remains", in: "displays")
    let full = try fixture.capture("display-solo-fill", in: output)
    var solo = SoloLayout()
    solo.mode = .third
    solo.learn = true
    fixture.model.settings.setSoloLayout(solo, on: display)
    let third = try fixture.capture("display-solo-third", in: output)
    try changedArtwork(full, third, topic: "Last-window layout on the selected display")
    fixture.navigation.inspect("Group tiling layout", in: "displays")
    let row = try fixture.capture("display-group-tiling-automatic", in: output)
    let rowSample = DisplayGroupTilingSample(display: display, windowCount: 3)
    try require(rowSample.plan?.columns == 3 && rowSample.plan?.rows == 1,
                "Automatic group preview did not use a row on a display that fits three columns")

    var changed = profile
    changed.groupLayout = GroupLayoutSettings(preference: .preferGrid)
    let key = display.id.storageKey
    fixture.model.settings.displayOverrides[key] = changed
    let grid = try fixture.capture("display-group-tiling-prefer-grid", in: output)
    try require(fixture.navigation.inspectedEntry?.id == "displays/Group tiling layout"
                && fixture.navigation.displayKey == key, "A group layout edit did not select its display and preview")
    try changedArtwork(row, grid, topic: "Group tiling preference")

    let gridDisplay = DisplayContext(id: display.id, visibleFrame: screen, range: range, profile: changed)
    let fallback = DisplayGroupTilingSample(display: gridDisplay, windowCount: 9)
    try require(fallback.plan?.frames.count == fallback.capacity && fallback.overflow == 9 - fallback.capacity
                && fallback.overflow > 0, "Group tiling sample did not show the maximum feasible group")

    fixture.navigation.groupTilingPreviewCount = 9
    fixture.model.settings.displayOverrides[key]?.groupLayout?.maximumColumns = 2
    _ = try fixture.capture("display-group-tiling-overflow", in: output)
    try require(fixture.navigation.inspectedEntry?.id == "displays/Maximum tiling columns"
                && fixture.navigation.groupTilingPreviewCount == 9,
                "An advanced control lost the existing group sample size or opened the wrong preview")

    let compact = SettingsFixture(.displays, size: CGSize(width: 550, height: 540),
                                  initialSettings: fixture.model.settings, displays: [display])
    defer { compact.window.close() }
    if let entry = SettingsCatalog.entries.first(where: { $0.id == "displays/Maximum tiling columns" }) {
        compact.navigation.groupTilingPreviewCount = 9
        compact.navigation.reveal(entry)
        _ = try compact.capture("display-group-tiling-overflow-compact-dark", in: output)
    } else {
        throw FixtureFailure(detail: "Advanced group tiling limit is missing from Settings search")
    }
    print("PASS Group tiling preview used the current display, capacity, preference and advanced limits")
}

@MainActor
private func verifyConditionalArtwork(in output: URL) throws {
    let ring = SettingsFixture(.ring, appearance: .aqua)
    defer { ring.window.close() }
    let click = "Click while pointing to span several columns"
    ring.navigation.inspect(click, in: "ring")
    ring.model.settings.ring.clickToSpan = false
    let pointed = try ring.capture("ring-one-column", in: output)
    ring.model.settings.ring.clickToSpan = true
    let spanned = try ring.capture("ring-two-column-span", in: output)
    try changedArtwork(pointed, spanned, topic: "Click-to-span selection")

    ring.navigation.inspect("Top band", in: "ring")
    let original = try ring.capture("ring-top-band-original", in: output)
    ring.model.settings.ring.topBand = 0.50
    let wider = try ring.capture("ring-top-band-wider", in: output)
    try changedArtwork(original, wider, topic: "Ring top-band guide")

    var settings = TesseraSettings.defaults
    var colourExample = Theme.default
    colourExample.name = "Inspector fixture"
    colourExample.outlineHex = "#007AFF"
    settings.customThemes = [colourExample]
    settings.themeName = colourExample.name
    settings.preview.showCurrentOutline = false
    let appearance = SettingsFixture(.overlay, appearance: .aqua, initialSettings: settings)
    defer { appearance.window.close() }
    appearance.navigation.inspect("Outline of the current frame", in: "overlay")
    let blue = try appearance.capture("appearance-outline-blue", in: output)
    appearance.model.settings.customThemes[0].outlineHex = "#DC1286"
    let magenta = try appearance.capture("appearance-outline-magenta", in: output)
    try require(!appearance.model.settings.preview.showCurrentOutline, "A colour example changed the user's outline setting")
    try changedArtwork(blue, magenta, topic: "Appearance outline colour with the real outline switched off")
}

@MainActor
private func verifyCycleTeaching(in output: URL) throws {
    let frame = CGRect(x: 0, y: 0, width: 2400, height: 1200)
    let range = SizingRule.range(for: frame.size, constants: .default)
    let display = DisplayContext(id: DisplayID(vendor: 1, model: 1, serial: 1, uuid: nil), visibleFrame: frame,
                                 range: range, profile: DisplayProfile(columns: 3, gap: 8, padding: 8))
    var state = CyclePreviewState(display: display)
    let cycle = Cycle(name: "left", steps: [.action(.leftHalf), .action(.rightHalf), .action(.center)])
    let initial = state.frame
    for index in [0, 1, 2, 0] {
        let expected = TargetResolver.frame(for: cycle.steps[index], display: display, current: state.frame)
        try require(state.advance(through: cycle, on: display), "Cycle example did not move at step \(index)")
        try require(state.stepIndex == index && state.frame == expected, "Cycle preview diverged from its layout command")
    }
    try require(state.frame != initial, "Cycle wrapped to an untiled sample")
    var duplicates = CyclePreviewState(display: display)
    let repeated = Cycle(name: "repeated", steps: [.action(.leftHalf), .action(.leftHalf), .action(.rightHalf)])
    for index in [0, 2, 0] {
        try require(duplicates.advance(through: repeated, on: display) && duplicates.stepIndex == index,
                    "Cycle sample failed to skip a duplicate frame")
    }
    let empty = Cycle(name: "empty", steps: [])
    try require(!state.advance(through: empty, on: display), "An empty cycle moved its example")
    // PRO-28: the stock right cycle keeps its geometry and names right-relative columns as the editor does.
    guard let right = Cycle.defaults.first(where: { $0.name == "right" }) else {
        throw FixtureFailure(detail: "The stock right cycle is missing")
    }
    var rightState = CyclePreviewState(display: display)
    for index in [0, 1, 2, 0] {
        let expected = TargetResolver.frame(for: right.steps[index], display: display, current: rightState.frame)
        try require(rightState.advance(through: right, on: display) && rightState.stepIndex == index
                    && rightState.frame == expected, "Right cycle preview diverged from its layout command")
    }
    try require(right.steps.map(\.previewSummary)
                == ["Right half", "Column 1 from the right", "Columns 2 from the right to 1 from the right"],
                "Cycles preview did not name right-relative columns as the editor does")
    var settings = TesseraSettings.defaults
    guard case .assigned = CycleShortcutStatus.resolve(for: cycle, in: settings) else {
        throw FixtureFailure(detail: "The stock cycle's active shortcut was not found")
    }
    settings.hotkeysEnabled = false
    guard case .paused = CycleShortcutStatus.resolve(for: cycle, in: settings) else {
        throw FixtureFailure(detail: "Paused shortcuts appeared active in Cycles")
    }
    try require(CycleShortcutStatus.resolve(for: empty, in: settings) == .unassigned,
                "An unassigned cycle appeared to have a shortcut")
    let fixture = SettingsFixture(.cycles, appearance: .aqua)
    defer { fixture.window.close() }
    _ = try fixture.capture("cycles-guidance-and-preview", in: output)
    try verifyCycleRecorder()
    print("PASS Cycles demonstrates the real layout sequence, wraps, and distinguishes assigned, paused and unassigned shortcuts")
}

@MainActor
private func verifyCycleRecorder() throws {
    var settings = TesseraSettings.defaults
    let cycle = Cycle(name: "Fixture cycle", steps: [.action(.leftHalf), .action(.rightHalf)])
    settings.cycles.append(cycle)
    let fixture = SettingsFixture(.cycles, appearance: .aqua, initialSettings: settings)
    defer { fixture.window.close() }
    let count = settings.hotkeys.count

    fixture.model.settings.hotkeysEnabled = false
    fixture.navigation.revealCycleShortcut(cycle.name, model: fixture.model)
    try require(fixture.navigation.highlight == "shortcuts/Enable global shortcuts" &&
                fixture.model.settings.hotkeys.count == count && !fixture.model.settings.hotkeysEnabled,
                "Opening the Cycle shortcut while paused changed its global state or bindings")

    fixture.model.settings.hotkeysEnabled = true
    fixture.navigation.revealCycleShortcut(cycle.name, model: fixture.model)
    guard let binding = fixture.navigation.shortcutDraft else {
        throw FixtureFailure(detail: "Set Shortcut did not prepare a recorder for the selected cycle")
    }
    try require(binding.hotkey.isNone && !binding.enabled &&
                fixture.navigation.highlight == "shortcuts/\(SettingsNavigation.shortcutAnchor(binding.id))",
                "Set Shortcut did not open the exact unassigned recorder")
    fixture.navigation.revealCycleShortcut(cycle.name, model: fixture.model)
    try require(fixture.model.settings.hotkeys.count == count &&
                fixture.navigation.highlight == "shortcuts/\(SettingsNavigation.shortcutAnchor(binding.id))",
                "Reopening a Cycle recorder saved or duplicated its temporary shortcut")
    fixture.navigation.pane = .cycles
    try require(fixture.navigation.shortcutDraft == nil && fixture.model.settings.hotkeys.count == count,
                "Abandoning Set Shortcut persisted an unrecorded shortcut")
    fixture.navigation.revealCycleShortcut(cycle.name, model: fixture.model)
    guard let draft = fixture.navigation.shortcutDraft else { throw FixtureFailure(detail: "Missing retry draft") }
    let key = Hotkey(keyCode: 12, modifiers: [.control, .option])
    fixture.navigation.saveCycleShortcut(key, draftID: draft.id, model: fixture.model)
    fixture.navigation.saveCycleShortcut(key, draftID: draft.id, model: fixture.model)
    let saved = CycleShortcutStatus.selection(for: cycle.name, in: fixture.model.settings).binding
    try require(fixture.navigation.shortcutDraft == nil && fixture.model.settings.hotkeys.count == count + 1
                && saved?.id == draft.id && saved?.hotkey == key && saved?.enabled == true,
                "Recording a cycle shortcut did not save exactly one enabled binding")
}

@MainActor
func changedArtwork(_ before: NSBitmapImageRep, _ after: NSBitmapImageRep, topic: String,
                            countingGreys: Bool = false) throws {
    try require(before.pixelsWide == after.pixelsWide && before.pixelsHigh == after.pixelsHigh,
                "\(topic) changed the window size")
    let (width, height) = (Double(before.pixelsWide), Double(before.pixelsHigh))
    var changed = 0
    // Restrict to the inspector and ignore neutral text. Greys count only in the illustration, whose text is fixed.
    let rows = countingGreys ? (0.22, 0.40) : (0.13, 0.53)
    for y in stride(from: Int(height * rows.0), to: Int(height * rows.1), by: 3) {
        for x in stride(from: Int(width * 0.755), to: Int(width * 0.97), by: 3) {
            guard let a = before.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                  let b = after.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            func saturation(_ colour: NSColor) -> CGFloat {
                let (r, g, b) = (colour.redComponent, colour.greenComponent, colour.blueComponent)
                return max(r, g, b) - min(r, g, b)
            }
            guard countingGreys || max(saturation(a), saturation(b)) >= 0.13 else { continue }
            if abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent)
                + abs(a.blueComponent - b.blueComponent) > 0.16 { changed += 1 }
        }
    }
    try require(changed > 14, "\(topic) changed only \(changed) samples in the illustration")
    print("PASS \(topic) changed the illustration (\(changed) samples)")
}
