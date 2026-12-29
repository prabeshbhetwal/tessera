import AppKit
import TesseraCore

/// Splits › Swapping windows and Ring › Drag to snap, with their live previews.
@MainActor
func verifyDragSettings(in output: URL) throws {
    let usual = SystemTiling.current
    defer { SystemTiling.current = usual }
    func reveal(_ id: String, in fixture: SettingsFixture) throws {
        guard let entry = SettingsCatalog.entries.first(where: { $0.id == id }) else { throw FixtureFailure(detail: "\(id) is not in the catalogue") }
        fixture.navigation.reveal(entry)
        // The form scrolls to the row, and macOS's own switches are read off the main thread.
        for _ in 0..<12 {
            _ = try fixture.window.bitmap()
            RunLoop.main.run(until: .now + 0.05)
        }
    }

    for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let splits = SettingsFixture(.splits, appearance: appearance)
        defer { splits.window.close() }
        try require(splits.model.settings.dragSwapsWindows, "Swapping doesn't start on")
        try reveal("splits/Drag a tiled window onto another to swap them", in: splits)
        let on = try splits.capture("drag-swap-on-\(name)", in: output)
        splits.model.settings.dragSwapsWindows = false
        let off = try splits.capture("drag-swap-off-\(name)", in: output)
        try changedArtwork(on, off, topic: "Swapping windows, \(name)", countingGreys: true)

        SystemTiling.current = { .off }
        let ring = SettingsFixture(.ring, appearance: appearance)
        defer { ring.window.close() }
        try require(!ring.model.settings.dragSnap.enabled, "Drag to snap doesn't start off")
        try reveal("ring/Snap windows dragged to a screen edge", in: ring)
        let idle = try ring.capture("drag-snap-off-\(name)", in: output)
        ring.model.settings.dragSnap.enabled = true
        let snapping = try ring.capture("drag-snap-on-\(name)", in: output)
        try changedArtwork(idle, snapping, topic: "Drag to snap, \(name)", countingGreys: true)
        try reveal("ring/Corners", in: ring)
        _ = try ring.capture("drag-snap-corners-\(name)", in: output)
        SystemTiling.current = { SystemTiling(sides: true, top: true, option: true) }
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: ring.window)
        // The row below brings the note under the section into view.
        try reveal("ring/Navigate the open ring with the keyboard", in: ring)
        _ = try ring.capture("drag-snap-macos-tiling-\(name)", in: output)
    }

    var snap = DragSnapSettings()
    let both = SystemTiling(sides: true, top: true)
    try require(DragSnapSection.conflict(snap, .off) == nil, "A conflict was reported without one")
    try require(DragSnapSection.conflict(snap, both)?.contains("edges and corners") == true, "The edges macOS keeps aren't named")
    (snap.sides, snap.corners) = (false, false)
    try require(DragSnapSection.conflict(snap, SystemTiling(sides: true)) == nil, "Edges that are off were reported as a conflict")
    try require(DragSnapSection.conflict(snap, both)?.contains("the top edge") == true, "The top edge isn't named")
    let off = DragSnapSample.description("Corners", DragSnapSettings(), SystemTiling(sides: true))
    try require(off.contains("macOS tiling is on") && !DragSnapSample.description("Corners", DragSnapSettings(), .off).contains("macOS"),
                "With Drag to snap off, the preview doesn't say macOS may still tile the window")
    var on = DragSnapSettings()
    on.enabled = true
    try require(DragSnapSample.description("Top edge", on, SystemTiling(top: true)).contains("macOS already tiles"),
                "The preview promises a snap at an edge macOS keeps")
    print("PASS Drag to snap says which edges macOS keeps")
}
