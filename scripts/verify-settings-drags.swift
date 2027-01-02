import AppKit
import SwiftUI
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

    // The real preview of a drag has no outline of the window, whatever Window Preview says.
    var outlined = TesseraSettings()
    outlined.dragSnap.enabled = true
    outlined.preview.showCurrentOutline = true
    var plain = outlined
    plain.preview.showCurrentOutline = false
    // Compare the rendered pixels directly. TIFF encoders can include metadata that differs between renders.
    func picture(_ view: some View) throws -> Data {
        let renderer = ImageRenderer(content: view.frame(width: 300, height: 190))
        renderer.scale = 1
        guard let image = renderer.cgImage, image.width == 300, image.height == 190,
              let context = CGContext(data: nil, width: 300, height: 190, bitsPerComponent: 8, bytesPerRow: 1200,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data else { throw FixtureFailure(detail: "Could not render the outline example") }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: 300, height: 190))
        return Data(bytes: pixels, count: context.bytesPerRow * context.height)
    }
    let ringSamples = try [outlined, plain].map { try picture(OverlaySample(theme: $0.activeTheme, action: .leftHalf)) }
    try require(ringSamples[0] != ringSamples[1], "The Ring's example lost its outline")
    for anchor in ["Left and right edges", "Corners", "Top edge"] {
        let samples = try [outlined, plain].map { try picture(DragSnapSample(settings: $0, anchor: anchor)) }
        try require(samples[0] == samples[1], "The Drag to snap example for \(anchor) outlines the window")
    }

    var snap = DragSnapSettings()
    let both = SystemTiling(sides: true, top: true)
    try require(DragSnapSection.conflict(snap, .off) == nil, "A conflict was reported without one")
    try require(DragSnapSection.conflict(snap, both)?.contains("edges and corners") == true, "The edges macOS keeps aren't named")
    (snap.sides, snap.corners) = (false, false)
    try require(DragSnapSection.conflict(snap, SystemTiling(sides: true)) == nil, "Edges that are off were reported as a conflict")
    try require(DragSnapSection.conflict(snap, both)?.contains("the top edge") == true, "The top edge isn't named")
    // Whatever is chosen in Tessera, an edge that macOS tiles is never said to leave the window alone.
    let anchors = ["Snap windows dragged to a screen edge", "Left and right edges", "Corners", "Top edge"]
    for choice in 0..<16 {
        var snap = DragSnapSettings()
        (snap.enabled, snap.sides, snap.corners, snap.top) = (choice & 1 != 0, choice & 2 != 0, choice & 4 != 0, choice & 8 != 0)
        for anchor in anchors {
            try require(DragSnapSample.description(anchor, snap, both).contains("macOS already tiles"), "\(anchor) hides that macOS tiles there")
            let own = DragSnapSample.description(anchor, snap, .off)
            try require(!own.contains("macOS") && !own.contains("leaves") && !own.contains("stays"), "\(anchor) promises too much: \(own)")
        }
    }
    var top = DragSnapSettings()
    (top.enabled, top.sides, top.corners) = (true, false, false)
    let sides = DragSnapSample.description("Left and right edges", top, SystemTiling(sides: true))
    try require(sides.contains("macOS already tiles") && !sides.contains("leaves the window"), "macOS side tiling with only Top edge chosen: \(sides)")
    try require(DragSnapSample.description("Top edge", top, SystemTiling(sides: true)).contains("fills the display"), "Tessera's own top edge isn't explained")
    print("PASS Drag to snap says which edges macOS keeps")
}
