import AppKit
import SwiftUI
import TesseraCore

@MainActor
func verifyPreviewRouting() throws {
    let previewPanes: Set<SettingsPane> = [.ring, .cycles, .displays, .splits, .overlay, .preview, .motion, .feedback]
    let wideSize = CGSize(width: SettingsView.width, height: SettingsView.height)
    let narrowSize = CGSize(width: 460, height: 430)
    let sidebarWidth: CGFloat = 220

    for pane in SettingsPane.allCases {
        let expected = previewPanes.contains(pane)
        try require(pane.hasLivePreview == expected, "Unexpected preview policy for \(pane.title)")
        let wide = SettingsLayout(size: wideSize, fittedSidebar: 180, prefersCompact: false,
                                  rememberedSidebar: sidebarWidth, hasLivePreview: pane.hasLivePreview)
        let narrow = SettingsLayout(size: narrowSize, fittedSidebar: 180, prefersCompact: false,
                                    rememberedSidebar: sidebarWidth, hasLivePreview: pane.hasLivePreview)
        try require(wide.previewDocked == expected && !wide.showsPreviewDrawer, "\(pane.title) used the wrong wide preview")
        try require(!narrow.previewDocked && narrow.showsPreviewDrawer == expected, "\(pane.title) used the wrong narrow preview")
        try require(narrow.previewWidth == 0, "\(pane.title) reserved a column at a narrow width")
        try require(wide.sidebarWidth == sidebarWidth, "\(pane.title) changed the shared sidebar width")
        if !expected {
            try require(wide.previewWidth == 0, "\(pane.title) reserved space for a hidden preview")
            let occupied = wide.sidebarWidth + wide.gap + wide.paneWidth + 2 * wide.inset
            try require(abs(occupied - wideSize.width) < 0.5, "\(pane.title) did not give the form the full available width")
        }
    }

    // Exercise the installed keyboard command in a single visible-state transition. A hidden drawer
    // must not claim the shortcut, including when arriving from a pane which displayed it.
    let compact = SettingsFixture(.preview, size: narrowSize)
    defer { compact.window.close() }
    _ = try compact.window.bitmap()
    try require(compact.shortcut("p", code: 35, modifiers: [.command, .option]), "Compact Window Preview did not offer its drawer")
    for pane in [SettingsPane.general, .automation, .shortcuts, .excludedApps, .updates, .about] {
        compact.navigation.pane = pane
        _ = try compact.window.bitmap()
        try require(!compact.shortcut("p", code: 35, modifiers: [.command, .option]), "\(pane.title) installed a hidden drawer shortcut")
    }

    let navigation = compact.navigation
    navigation.pane = .preview
    navigation.inspect("Fill opacity", in: "preview")
    try require(navigation.inspectedEntry?.id == "preview/Fill opacity", "Preview control did not select its example")
    navigation.inspect("Restore Defaults", in: "preview")
    try require(navigation.inspectedEntry?.id == "preview/Fill opacity", "Restore Defaults displaced the current visual sample")
    navigation.pane = .feedback
    navigation.inspect("Position", in: "feedback")
    navigation.inspect("Announce the selection with VoiceOver", in: "feedback")
    try require(navigation.inspectedEntry?.id == "feedback/Position", "VoiceOver preference displaced the message sample")
    navigation.pane = .motion
    let original = TesseraSettings.defaults
    var longer = original
    longer.snapSeconds = original.snapSeconds == 0.42 ? 0.6 : 0.42
    for anchor in ["Speed", "Duration"] {
        navigation.inspect(anchor, in: "motion")
        try require(navigation.inspectedEntry?.id == "motion/\(anchor)", "Could not inspect \(anchor)")
        navigation.inspectChange(from: original, to: longer)
        try require(navigation.inspectedEntry?.id == "motion/\(anchor)", "Editing snap duration displaced \(anchor)")
    }
    print("PASS eight preview panes retain their right column or drawer; six form-only panes use the full form")
    print("PASS form-only panes leave Option–Command–P free and shared snap edits retain either inspected row")
}

@MainActor
func verifySidebarGeometry(in output: URL) throws {
    let size = CGSize(width: SettingsView.width, height: SettingsView.height)
    let surface = SettingsSidebarMetrics.surface
    for compact in [false, true] {
        let inset = SettingsSidebarMetrics.rowInset(compact: compact)
        let row = SettingsSidebarMetrics.rowSurface(compact: compact)
        let mode = compact ? "compact" : "titled"
        let continuous: Bool
        switch (surface.style, row.style) {
        case (.continuous, .continuous): continuous = true
        default: continuous = false
        }
        try require(continuous, "The \(mode) sidebar uses different corner families")
        try require(surface.cornerSize.width == row.cornerSize.width + inset &&
                    surface.cornerSize.height == row.cornerSize.height + inset,
                    "The \(mode) sidebar row surface is not inset concentrically")

        let width: CGFloat = 240
        let layout = SettingsLayout(size: size, fittedSidebar: 180, prefersCompact: compact,
                                    rememberedSidebar: width, hasLivePreview: false)
        let sidebar = SettingsFixture(.general, compactSidebar: compact, sidebarWidth: width)
        defer { sidebar.window.close() }
        let top = try sidebar.capture("settings-sidebar-\(mode)-first", in: output)
        sidebar.navigation.pane = .automation
        let next = try sidebar.capture("settings-sidebar-\(mode)-second", in: output)

        // Both panes share the same form-only layout. The only changing bands at these x positions
        // are the selection plates and labels, whose longest horizontal extent is the plate.
        let surfaceStart = Int(layout.inset.rounded())
        let surfaceEnd = Int((layout.inset + layout.sidebarWidth).rounded())
        let activeColumns = try differingSidebarColumns(top, next, sidebar: (surfaceStart + 2)..<(surfaceEnd - 2))
        guard let left = activeColumns.first, let right = activeColumns.last else {
            throw FixtureFailure(detail: "No rendered selection plate found for \(mode) sidebar")
        }
        let leadingInset = left - surfaceStart
        let trailingInset = surfaceEnd - right - 1
        try require(abs(CGFloat(leadingInset) - inset) <= 2 && abs(CGFloat(trailingInset) - inset) <= 2,
                    "\(mode) plates have \(leadingInset)/\(trailingInset) pt insets, expected \(inset) pt on both sides")
        print("PASS \(mode) sidebar shares the continuous surface and renders symmetric plate insets")
    }
}

@MainActor
private func differingSidebarColumns(_ first: NSBitmapImageRep, _ second: NSBitmapImageRep,
                                    sidebar: Range<Int>) throws -> [Int] {
    try require(first.pixelsWide == second.pixelsWide && first.pixelsHigh == second.pixelsHigh,
                "Sidebar capture sizes differ")
    let scale = CGFloat(first.pixelsWide) / first.size.width
    let height = first.pixelsHigh
    return sidebar.filter { point in
        let x = Int((CGFloat(point) * scale).rounded())
        var changed = 0
        for y in stride(from: Int(Double(height) * 0.05), to: Int(Double(height) * 0.28), by: 3) {
            if colourDistance(first.colorAt(x: x, y: y), second.colorAt(x: x, y: y)) > 0.055 { changed += 1 }
            if changed >= 6 { return true }
        }
        return false
    }
}

@MainActor
func verifyAutomaticMotion(in output: URL) throws {
    let controls = [
        ("snap", "motion/Speed"),
        ("morph", "motion/Animate the preview between selections"),
        ("ring", "motion/Animate Ring selection"),
    ]
    var settings = TesseraSettings.defaults
    settings.snapSeconds = 0.32
    settings.preview.morph = true
    settings.preview.springResponse = 0.18
    settings.ring.selectionMotionEnabled = true

    for (name, id) in controls {
        guard let entry = SettingsCatalog.entries.first(where: { $0.id == id }) else {
            throw FixtureFailure(detail: "Missing Motion route \(id)")
        }
        var sampleSettings = settings
        if name == "ring" {
            sampleSettings.ring.showRing = false
            sampleSettings.ring.directions = false
        }
        let moving = motionWindow(settings: sampleSettings, entry: entry, reduceMotion: false)
        defer { moving.close() }
        let before = try moving.bitmap(after: 0.10, includingChrome: false)
        let changed = try awaitMotionChange(in: moving, from: before)
        guard let changed else { throw FixtureFailure(detail: "\(name) preview never advanced without input") }
        try writeBitmap(before, named: "settings-motion-\(name)-before", in: output)
        try writeBitmap(changed, named: "settings-motion-\(name)-automatic", in: output)

        let still = motionWindow(settings: settings, entry: entry, reduceMotion: true)
        defer { still.close() }
        let staticFrame = try still.bitmap(after: 0.12, includingChrome: false)
        // Two samples span the start delay and the first autonomous transition in the active case.
        for delay in [0.50, 0.80] {
            let later = try still.bitmap(after: delay, includingChrome: false)
            let changedSamples = try motionPixelChanges(staticFrame, later)
            try require(changedSamples <= 2, "\(name) preview moved under Reduce Motion (\(changedSamples) samples)")
        }
        try writeBitmap(staticFrame, named: "settings-motion-\(name)-reduced", in: output)
        print("PASS \(name) preview advances without input and stays still under Reduce Motion")
    }
}

@MainActor
func captureFullWindowExamples(in output: URL) throws {
    let sidebar = SettingsFixture(.general, appearance: .aqua, compactSidebar: true)
    _ = try sidebar.capture("settings-general-compact-sidebar-light", in: output)
    sidebar.window.close()

    var settings = TesseraSettings.defaults
    settings.snapSeconds = 0.48
    let motion = SettingsFixture(.motion, appearance: .aqua, initialSettings: settings)
    defer { motion.window.close() }
    // Mount the production shell before directing its inspector to the duration control.
    _ = try motion.window.bitmap()
    motion.navigation.inspect("Duration", in: "motion")
    let before = try motion.window.bitmap(after: 0.06)
    let beforeEntry = motion.navigation.inspectedEntry?.id
    try writeBitmap(before, named: "settings-motion-duration-full-before-light", in: output)

    let rightPanel = PixelRegion(horizontal: 0.76..<0.975, vertical: 0.07..<0.93)
    let settled = try motion.window.bitmap(after: 0.75)
    let settledEntry = motion.navigation.inspectedEntry?.id
    let changes = try motionPixelChanges(before, settled, region: rightPanel)
    let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let probe = "Motion full-window sample \(beforeEntry ?? "none") → \(settledEntry ?? "none"), "
        + "system Reduce Motion \(reduced), \(changes) changed right-panel samples"
    FileHandle.standardError.write(Data((probe + "\n").utf8))
    if beforeEntry != "motion/Duration" || settledEntry != "motion/Duration" {
        try writeBitmap(settled, named: "settings-motion-duration-full-settled-probe-light", in: output)
        throw FixtureFailure(detail: "Motion › Duration was displaced during full-window rendering")
    }
    if reduced {
        try writeBitmap(settled, named: "settings-motion-duration-full-after-light", in: output)
        let later = try motion.window.bitmap(after: 0.65)
        let laterChanges = try motionPixelChanges(settled, later, region: rightPanel)
        try require(changes <= 2 && laterChanges <= 2, "Full Settings Motion advanced under Reduce Motion")
        print("PASS Motion › Duration stays still in full Settings under system Reduce Motion")
        return
    }

    let after: NSBitmapImageRep
    if changes > 12 {
        after = settled
    } else if let changed = try awaitMotionChange(in: motion.window, from: before,
                                                  region: rightPanel, includingChrome: true) {
        after = changed
    } else {
        try writeBitmap(settled, named: "settings-motion-duration-full-settled-probe-light", in: output)
        throw FixtureFailure(detail: "Motion › Duration did not advance in the full Settings window "
                             + "(\(changes) changed right-panel samples, system Reduce Motion \(reduced))")
    }

    try writeBitmap(after, named: "settings-motion-duration-full-after-light", in: output)
    let form = PixelRegion(horizontal: 0.24..<0.71, vertical: 0.10..<0.47)
    let formChanges = try motionPixelChanges(before, after, region: form)
    try require(formChanges <= 8, "The Motion form changed alongside the example (\(formChanges) samples)")
    print("PASS Motion › Duration moves only the right-panel example in full Settings")
}

@MainActor
private func motionWindow(settings: TesseraSettings, entry: SettingsEntry, reduceMotion: Bool) -> FixtureWindow {
    let view = MotionDemo(settings: settings, entry: entry, direction: 2, compact: false, artworkHeight: 190,
                          playbackEnabled: true, reduceMotionOverride: reduceMotion)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor))
    return .holding(view, size: CGSize(width: 284, height: 255))
}

private struct PixelRegion {
    let horizontal: Range<Double>
    let vertical: Range<Double>

    // A standalone example includes some edge padding and explanation below the artwork.
    static let artwork = PixelRegion(horizontal: (1.0 / 9)..<(8.0 / 9), vertical: (1.0 / 12)..<0.75)
}

@MainActor
private func awaitMotionChange(in window: FixtureWindow, from before: NSBitmapImageRep,
                               region: PixelRegion = .artwork, includingChrome: Bool = false) throws -> NSBitmapImageRep? {
    let deadline = ContinuousClock.now + .seconds(2)
    repeat {
        let after = try window.bitmap(after: 0.10, includingChrome: includingChrome)
        if try motionPixelChanges(before, after, region: region) > 12 { return after }
    } while ContinuousClock.now < deadline
    return nil
}

@MainActor
private func motionPixelChanges(_ before: NSBitmapImageRep, _ after: NSBitmapImageRep,
                                region: PixelRegion = .artwork) throws -> Int {
    try require(before.pixelsWide == after.pixelsWide && before.pixelsHigh == after.pixelsHigh, "Motion capture sizes differ")
    let width = Double(before.pixelsWide)
    let height = Double(before.pixelsHigh)
    let left = Int(width * region.horizontal.lowerBound)
    let right = Int(width * region.horizontal.upperBound)
    let top = Int(height * region.vertical.lowerBound)
    let bottom = Int(height * region.vertical.upperBound)
    var count = 0
    for y in stride(from: top, to: bottom, by: 5) {
        for x in stride(from: left, to: right, by: 5) {
            if colourDistance(before.colorAt(x: x, y: y), after.colorAt(x: x, y: y)) > 0.11 { count += 1 }
        }
    }
    return count
}

@MainActor
private func colourDistance(_ first: NSColor?, _ second: NSColor?) -> CGFloat {
    guard let first = first?.usingColorSpace(.sRGB), let second = second?.usingColorSpace(.sRGB) else { return 0 }
    return abs(first.redComponent - second.redComponent) + abs(first.greenComponent - second.greenComponent)
        + abs(first.blueComponent - second.blueComponent)
}
