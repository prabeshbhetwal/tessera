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

    let feedback = SettingsFixture(.feedback, appearance: .aqua)
    defer { feedback.window.close() }
    feedback.navigation.inspect("Stays for", in: "feedback")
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
    try require(locked == SplitOrderSample.frames(restoresOrder: true, gapPlacement: .followsNeighbour),
                "The gap example changed the saved layout when Restore last order was enabled")

    let splits = SettingsFixture(.splits, appearance: .aqua)
    defer { splits.window.close() }
    splits.navigation.inspect("Empty space when order changes", in: "splits")
    splits.model.settings.splitRestoresOrder = true
    let restored = try splits.capture("split-gap-with-original-order", in: output)
    splits.model.settings.splitGapPlacement = .followsNeighbour
    _ = try splits.capture("split-gap-stored-while-original-order-enabled", in: output)
    splits.model.settings.splitRestoresOrder = false
    splits.navigation.inspect("Empty space when order changes", in: "splits")
    let follows = try splits.capture("split-gap-follows-window", in: output)
    splits.model.settings.splitGapPlacement = .staysInPlace
    let fixed = try splits.capture("split-gap-fixed-on-screen", in: output)
    try changedArtwork(fixed, follows, topic: "Split gap policy when the current order is kept")
    try changedArtwork(restored, follows, topic: "Restoring the original order versus keeping the current order")
    try verifyCycleTeaching(in: output)
    try verifyConditionalArtwork(in: output)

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
    print("PASS Cycles demonstrates the real layout sequence, wraps, and distinguishes assigned, paused and unassigned shortcuts")
}

@MainActor
private func changedArtwork(_ before: NSBitmapImageRep, _ after: NSBitmapImageRep, topic: String) throws {
    try require(before.pixelsWide == after.pixelsWide && before.pixelsHigh == after.pixelsHigh,
                "\(topic) changed the window size")
    let width = Double(before.pixelsWide)
    let height = Double(before.pixelsHigh)
    var changed = 0
    // Restrict to the inspector. Ignore neutral text and count altered diagram colours.
    for y in stride(from: Int(height * 0.13), to: Int(height * 0.53), by: 3) {
        for x in stride(from: Int(width * 0.755), to: Int(width * 0.97), by: 3) {
            guard let a = before.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                  let b = after.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            func saturation(_ colour: NSColor) -> CGFloat {
                let (r, g, b) = (colour.redComponent, colour.greenComponent, colour.blueComponent)
                return max(r, g, b) - min(r, g, b)
            }
            guard max(saturation(a), saturation(b)) >= 0.13 else { continue }
            if abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent)
                + abs(a.blueComponent - b.blueComponent) > 0.16 { changed += 1 }
        }
    }
    try require(changed > 14, "\(topic) changed only \(changed) samples in the illustration")
    print("PASS \(topic) changed the illustration (\(changed) samples)")
}
