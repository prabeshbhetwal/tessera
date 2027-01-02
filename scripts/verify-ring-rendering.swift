import AppKit
import QuartzCore
import TesseraCore

/// Compile with the production overlay files and the TesseraCore SwiftPM objects.
/// Offscreen rendering verifies real drawing code without Accessibility or changing desktop windows.
@main
struct VerifyRingRendering {
    @MainActor static func main() throws {
        let left = CGRect(x: -1200, y: 0, width: 1200, height: 900)
        let screens = [left, left.offsetBy(dx: 1200, dy: 0)]
        precondition(OverlayController.captionOwner(at: .zero, frames: screens) == 1)
        precondition(OverlayController.captionOwner(at: CGPoint(x: 1200, y: 900), frames: screens) == 1)
        precondition(OverlayController.captionOwner(at: CGPoint(x: 1201, y: 900), frames: screens) == nil)
        _ = NSApplication.shared
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let sheet = CALayer()
        sheet.frame = CGRect(x: 0, y: 0, width: 960, height: 560)
        let display = DisplayID(vendor: 1, model: 1, serial: 1, uuid: nil)
        var light = Theme.default
        light.ring.fillHex = "#EEF0F4"
        light.ring.strokeHex = "#242831"
        light.labelHex = "#F6F7FA"
        light.labelTextHex = "#242831"
        light.accentHex = "#007AFF"
        let states: [(String, Selection, Bool)] = [
            ("READY", .none, false),
            ("DIRECTION", .wedge(index: 2, action: .rightHalf), false),
            ("KEYBOARD", .span(display: display, span: ColumnSpan(columns: 1...2, band: .top)), true),
        ]
        var checked = 0
        let aqua = NSAppearance(named: .aqua)!
        let darkAqua = NSAppearance(named: .darkAqua)!
        let lightHUD = OverlayController.hudColours(in: aqua, reduceTransparency: true, increaseContrast: true)
        let darkHUD = OverlayController.hudColours(in: darkAqua, reduceTransparency: true, increaseContrast: true)
        precondition(lightHUD.background != nil && darkHUD.background != nil && lightHUD.background != darkHUD.background)
        precondition(lightHUD.border != darkHUD.border)
        precondition(OverlayController.hudColours(in: darkAqua, reduceTransparency: false, increaseContrast: false).background == nil)
        checked += 3
        for (row, theme) in [Theme.default, light].enumerated() {
            for (column, state) in states.enumerated() {
                let cell = CALayer()
                cell.frame = CGRect(x: column * 320, y: (1 - row) * 280, width: 320, height: 280)
                cell.backgroundColor = HexColor.cgColor(row == 0 ? "#252830" : "#E2E5EB")
                sheet.addSublayer(cell)
                let name = CATextLayer()
                name.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
                name.fontSize = 11
                name.foregroundColor = HexColor.cgColor(theme.ring.strokeHex, alpha: 0.7)
                name.string = state.0
                name.alignmentMode = .center
                name.contentsScale = 2
                name.frame = CGRect(x: 0, y: 250, width: 320, height: 18)
                cell.addSublayer(name)
                let ring = RingSettings.default
                let center = CGPoint(x: 160, y: 167)
                // The live app uses NSVisualEffectView; this image uses an opaque material stand-in.
                let backing = CAShapeLayer()
                backing.path = RingGeometry.path(center: center, ring: ring)
                backing.fillColor = HexColor.cgColor(theme.ring.fillHex)
                cell.addSublayer(backing)
                let dial = RingLayer()
                dial.configure(bounds: cell.bounds, center: center, ring: ring, theme: theme, scale: 2)
                if case let .wedge(index, _) = state.1 { dial.setActive(index) }
                if case let .span(_, span) = state.1 { dial.setSpan(span, columns: 4) }
                dial.setCancelling(state.1 == .none)
                dial.setPointMode(state.2)
                cell.addSublayer(dial.root)
                let caption = RingCaptionLayer()
                caption.configure(bounds: cell.bounds, center: center, ring: ring, theme: theme, scale: 2)
                caption.render(.make(selection: state.1, ring: ring, keyboard: state.2,
                                     keyboardEnabled: true, tapToTile: false, cancelling: false))
                cell.addSublayer(caption.root)
                assertCaptionInside(caption, bounds: cell.bounds)
                checked += 1
            }
        }
        // Edge anchoring, non-origin displays, hidden labels and unusual configured ring sizes.
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        for center in [CGPoint(x: 2, y: 2), CGPoint(x: 798, y: 598), CGPoint(x: 400, y: 30)] {
            for radius in [20.0, 50, 140] {
                var ring = RingSettings.default
                ring.radius = radius
                let caption = RingCaptionLayer()
                caption.configure(bounds: bounds, center: center, ring: ring, theme: .default, scale: 2)
                caption.render(.make(selection: .none, ring: ring, keyboard: false,
                                     keyboardEnabled: true, tapToTile: false, cancelling: true))
                assertCaptionInside(caption, bounds: bounds)
                checked += 1
            }
        }
        let hidden = RingCaptionLayer()
        hidden.configure(bounds: bounds, center: CGPoint(x: -400, y: 300), ring: .default, theme: .default, scale: 2)
        precondition(hidden.root.isHidden, "A non-origin display must not show a stray caption")
        for radius in [20.0, 50, 140] {
            for thickness in [1.0, 22, 100] {
                var ring = RingSettings.default
                ring.radius = radius; ring.thickness = thickness
                for index in 0..<8 {
                    let path = RingGeometry.tilePath(index: index, center: .zero, ring: ring)
                    precondition(!path.boundingBox.isNull && path.boundingBox.width.isFinite)
                    checked += 1
                }
            }
        }
        CATransaction.commit()
        // Layout targets must correspond to the actual gesture directions, with no overlapping tiles.
        let ring = RingSettings.default
        let engine = SelectionEngine(ring: ring)
        for i in 0..<8 {
            let tile = RingGeometry.tileRect(index: i, center: .zero, ring: ring)
            let selection = engine.select(origin: .zero, cursor: CGPoint(x: tile.midX, y: tile.midY), displays: [], anchor: nil)
            precondition(selection == .wedge(index: i, action: ring.wedges[i]), "Tile and gesture direction disagree")
            for j in (i + 1)..<8 {
                precondition(!tile.intersects(RingGeometry.tileRect(index: j, center: .zero, ring: ring)), "Layout tiles overlap")
                checked += 1
            }
            checked += 1
        }
        let transition = RingLayer()
        transition.configure(bounds: bounds, center: CGPoint(x: 400, y: 300), ring: ring, theme: .default, scale: 2)
        transition.setSpan(ColumnSpan(columns: 1...2, band: .top), columns: 4)
        precondition(named("destination-preview", in: transition.root)?.path != nil)
        precondition(!namedLayer("column-preview", in: transition.root)!.isHidden)
        transition.setActive(nil)
        precondition(named("destination-preview", in: transition.root)?.path == nil, "Returning to centre kept a stale destination")
        transition.setActive(2)
        precondition(named("destination-preview", in: transition.root)?.path != nil)
        precondition(namedLayer("column-preview", in: transition.root)!.isHidden, "Direction selection drew a centre card")
        transition.setSpan(ColumnSpan(columns: 0...0, band: .full), columns: 3, portrait: true)
        precondition(named("destination-preview", in: transition.root)!.path!.boundingBox.height > 0)
        transition.setActive(nil)
        precondition(named("destination-preview", in: transition.root)?.path == nil)
        checked += 7
        checked += verifySelectionMotion(bounds: bounds)
        checked += verifySettingsDialHitRegions()
        checked += verifyCrossDisplayPreview()
        checked += try VerifyPreviewRendering.run(pictures: CommandLine.arguments.dropFirst(2).first.map { URL(filePath: $0) })
        let output = CommandLine.arguments.dropFirst().first ?? "/tmp/tessera-ring-redesign-preview.png"
        let context = CGContext(data: nil, width: 1920, height: 1120, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: 2, y: 2)
        sheet.render(in: context)
        let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
        print("Passed \(checked + 1) production-layer rendering/geometry checks. Preview: \(output)")
    }

    private static func verifySettingsDialHitRegions() -> Int {
        var smallest = RingSettings.default, largest = RingSettings.default
        smallest.radius = SettingsGeometryLimits.ringRadius.lowerBound
        smallest.thickness = SettingsGeometryLimits.ringThickness.lowerBound
        largest.radius = SettingsGeometryLimits.ringRadius.upperBound
        largest.thickness = SettingsGeometryLimits.ringThickness.upperBound
        largest.flickDistance = 220
        let viewports = [CGSize(width: 96, height: 160), CGSize(width: 510, height: 200), CGSize(width: 700, height: 156)]
        var checks = 0
        for ring in [smallest, .default, largest] {
            for viewport in viewports {
                let layout = RingDiagram.layout(for: viewport, ring: ring)!
                let middle = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
                for i in 0..<8 {
                    let glyph = RingGeometry.glyphRect(index: i, center: layout.centre, ring: ring, aspect: 1.6)
                    let x = (glyph.midX - layout.centre.x) * layout.zoom
                    let y = (layout.centre.y - glyph.midY) * layout.zoom
                    // Include spare hit room on both sides of the painted centre.
                    for offset in [0.86, 1, 1.14] {
                        let point = CGPoint(x: middle.x + x * offset, y: middle.y + y * offset)
                        precondition(RingDiagram.wedge(at: point, size: viewport, ring: ring) == i, "A displayed glyph missed its wedge")
                        checks += 1
                    }
                }
                for blank in [middle, CGPoint(x: middle.x + layout.innerHitRadius / 2, y: middle.y),
                              CGPoint(x: 0, y: middle.y), CGPoint(x: viewport.width, y: middle.y),
                              CGPoint(x: middle.x, y: 0), CGPoint(x: middle.x, y: viewport.height)] {
                    precondition(RingDiagram.wedge(at: blank, size: viewport, ring: ring) == nil, "Empty space intercepted a click")
                    checks += 1
                }
            }
        }
        precondition(RingDiagram.wedge(at: .zero, size: .zero, ring: .default) == nil)
        return checks + 1
    }

    @MainActor private static func verifySelectionMotion(bounds: CGRect) -> Int {
        var motion = RingMotion()
        precondition(motion.select(7, at: 0))
        precondition(motion.glyph(0, at: 0.04).scale == 1 && motion.glyph(0, at: 0.10).scale > 1)
        precondition(motion.glyph(6, at: 0.10).lift > 0 && motion.glyph(5, at: 0.10).scale == 1)
        precondition(abs(motion.glyph(7, at: 0.4).scale - 1.16) < 0.0001)
        precondition(motion.select(0, at: 0.4))
        let midway = motion.orbit(at: 0.46)!
        precondition(midway.angle > 7 && midway.tail < midway.angle && midway.tailOpacity > 0)
        let oldPoses = (0..<8).map { motion.glyph($0, at: 0.46) }
        precondition(motion.select(7, at: 0.46))
        precondition(abs(motion.orbit(at: 0.46)!.angle - midway.angle) < 0.0001)
        precondition((0..<8).map { motion.glyph($0, at: 0.46) } == oldPoses, "Reversal jumped")
        let future = motion.orbit(at: 0.60)
        precondition(!motion.select(7, at: 0.49) && motion.orbit(at: 0.60) == future)
        precondition(abs(motion.orbit(at: 0.85)!.angle - 7) < 0.0001)
        let glyph = RingGeometry.glyphRect(index: 2, center: .zero, ring: .default, aspect: 1.6)
        let peakRightEdge = glyph.midX + glyph.width * RingMotion.maximumScale / 2 + RingMotion.maximumLift
        precondition(RingGeometry.orbitRadius(.default) - 2 > peakRightEdge, "The arc overlaps the lifted glyph")

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let dial = RingLayer()
        let center = CGPoint(x: 400, y: 300)
        dial.configure(bounds: bounds, center: center, ring: .default, theme: .default, scale: 2, reduceMotion: false)
        let marker = named("orbit-marker", in: dial.root)!
        let selected = namedLayer("direction-glyph-0", in: dial.root)!
        let neighbour = namedLayer("direction-glyph-7", in: dial.root)!
        let opposite = namedLayer("direction-glyph-4", in: dial.root)!
        dial.setActive(0)
        precondition(!marker.isHidden && selected.animation(forKey: "ripple-scale") != nil)
        precondition(neighbour.animation(forKey: "ripple-position") != nil && opposite.animationKeys()?.isEmpty != false)
        var closed = false
        marker.path!.applyWithBlock { if $0.pointee.type == .closeSubpath { closed = true } }
        precondition(!closed && marker.path!.boundingBox.width < marker.bounds.width / 4, "Orbit is more than an open arc")
        dial.setActive(7)
        precondition(marker.animation(forKey: "orbit-turn") != nil)
        dial.setSpan(ColumnSpan(columns: 0...0, band: .full), columns: 3)
        dial.setPointMode(true)
        precondition(marker.isHidden && selected.animationKeys()?.isEmpty != false)
        dial.setActive(0)
        dial.setPointMode(false)
        precondition(!marker.isHidden && selected.animation(forKey: "ripple-scale") != nil)
        dial.clear()
        precondition(marker.isHidden && selected.transform.m11 == 1 && selected.animationKeys()?.isEmpty != false)

        var disabled = RingSettings.default
        disabled.selectionMotionEnabled = false
        for (ring, reduced) in [(RingSettings.default, true), (disabled, false)] {
            dial.configure(bounds: bounds, center: center, ring: ring, theme: .default, scale: 2, reduceMotion: reduced)
            dial.setActive(0)
            dial.setActive(7)
            precondition(!marker.isHidden && marker.animationKeys()?.isEmpty != false)
            precondition(selected.transform.m11 == 1 && selected.animationKeys()?.isEmpty != false)
            precondition(named("orbit-tail", in: dial.root)!.isHidden)
        }
        var arrows = RingSettings.default
        arrows.iconStyle = .arrows
        dial.configure(bounds: bounds, center: center, ring: arrows, theme: .default, scale: 2, reduceMotion: true)
        dial.setActive(0)
        precondition(named("glyph-outline", in: selected)?.strokeColor == HexColor.cgColor(Theme.default.accentHex))
        return 24
    }

    @MainActor private static func verifyCrossDisplayPreview() -> Int {
        let source = CGRect(x: 0, y: 0, width: 800, height: 600)
        let destination = CGRect(x: 800, y: 0, width: 400, height: 800)
        let original = CGRect(x: 160, y: 100, width: 500, height: 400)
        let target = CGRect(x: 810, y: 50, width: 350, height: 650)
        let neighbour = CGRect(x: 650, y: 200, width: 350, height: 300)
        let layers = PreviewLayers(frame: target, label: "Rows 2–3", dimRects: [neighbour], fromOutline: original,
                                   style: .tint, animate: false, springResponse: 0)
        let preview = PreviewLayer()
        preview.layout(bounds: source, scale: 2)
        preview.render(layers, image: nil, on: source, style: PreviewSettings(), theme: .default)
        let fill = namedLayer("destination-fill", in: preview.root)!
        let outline = named("current-window-outline", in: preview.root)!
        let dim = named("neighbour-dimming", in: preview.root)!
        precondition(!preview.root.isHidden && fill.isHidden, "Source display lost its preview-only overlay")
        // Drawn just inside the window's edges, its halo reaching them.
        let halo = (outline.lineWidth + 3) / 2
        precondition(outline.path?.boundingBox.insetBy(dx: -halo, dy: -halo) == original, "Current window outline was lost")
        precondition(dim.path?.boundingBox == neighbour, "Covered neighbour was not dimmed on the source display")

        preview.layout(bounds: CGRect(origin: .zero, size: destination.size), scale: 2)
        preview.render(layers, image: nil, on: destination, style: PreviewSettings(), theme: .default)
        precondition(!fill.isHidden && fill.frame == target.offsetBy(dx: -destination.minX, dy: 0))
        precondition(outline.path == nil && dim.path?.boundingBox == neighbour.offsetBy(dx: -destination.minX, dy: 0))
        return 5
    }

    @MainActor private static func assertCaptionInside(_ caption: RingCaptionLayer, bounds: CGRect) {
        let frame = caption.root.sublayers!.first!.frame
        precondition(bounds.contains(frame), "Caption clipped at \(frame)")
    }

    @MainActor private static func named(_ name: String, in layer: CALayer) -> CAShapeLayer? {
        if layer.name == name { return layer as? CAShapeLayer }
        return layer.sublayers?.compactMap { named(name, in: $0) }.first
    }

    @MainActor private static func namedLayer(_ name: String, in layer: CALayer) -> CALayer? {
        if layer.name == name { return layer }
        return layer.sublayers?.compactMap { namedLayer(name, in: $0) }.first
    }
}
