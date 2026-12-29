import AppKit
import QuartzCore
import TesseraCore

/// The outline of the window about to move and the outlines of where its neighbours will go, drawn by the production
/// `PreviewLayer`. Part of `verify-ring-rendering`; `pictures` is a folder for sample pictures.
@MainActor
enum VerifyPreviewRendering {
    private static let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private static let current = CGRect(x: 0, y: 0, width: 720, height: 900)
    private static let target = CGRect(x: 0, y: 0, width: 960, height: 900)
    private static let goal = CGRect(x: 960, y: 0, width: 480, height: 900)

    static func run(pictures: URL?) throws -> Int {
        let checked = outlineReadsOnAnyWallpaper() + goalsAreSecondary() + layersAreReusedAndStill() + eachDisplayDrawsItsOwn() + (try runDrags(pictures: pictures))
        measureCost()
        if let pictures { try save(pictures) }
        return checked
    }

    private static func layers(_ current: CGRect? = current, goals: [CGRect] = [goal]) -> PreviewLayers {
        PreviewLayers(frame: target, label: nil, dimRects: [], fromOutline: current, neighbourGoals: goals, style: .tint,
                      animate: false, springResponse: 0)
    }

    private static func shape(_ name: String, in preview: PreviewLayer) -> CAShapeLayer {
        preview.root.sublayers!.first { $0.name == name } as! CAShapeLayer
    }

    /// The outline is dashes on a band, so one of the two always stands out from what is behind it, and from the other.
    private static func outlineReadsOnAnyWallpaper() -> Int {
        var checked = 0
        // The window alone: no destination over it.
        let alone = PreviewLayers(frame: CGRect(x: 5000, y: 0, width: 10, height: 10), label: nil, dimRects: [],
                                  fromOutline: CGRect(x: 0, y: 0, width: 200, height: 100), style: .tint, animate: false, springResponse: 0)
        for theme in Theme.builtIn {
            for wallpaper in stride(from: 0.0, through: 1, by: 0.125) {
                for contrast in [false, true] {
                    let preview = PreviewLayer()
                    let bounds = CGRect(x: 0, y: 0, width: 200, height: 100)
                    preview.layout(bounds: bounds, scale: 1)
                    preview.render(alone, image: nil, on: bounds, style: theme.preview, theme: theme, increaseContrast: contrast)
                    let image = bitmap(bounds.size, background: CGColor(gray: wallpaper, alpha: 1)) { preview.root.render(in: $0) }
                    // Along the middle of the band at the window's top edge, which is also the screen's.
                    let row = contrast ? 3 : 2
                    let band = (20..<180).map { luminance(image, $0, row) }
                    let behind = luminance(image, 100, 50)
                    precondition(ratio(band.max()!, band.min()!) >= 3, "\(theme.name) outline dashes don't stand out on \(wallpaper)")
                    precondition(max(ratio(band.max()!, behind), ratio(band.min()!, behind)) >= 3,
                                 "\(theme.name) outline is lost on a \(wallpaper) wallpaper")
                    checked += 1
                }
            }
        }
        return checked
    }

    private static func goalsAreSecondary() -> Int {
        let preview = PreviewLayer()
        preview.layout(bounds: screen, scale: 2)
        let style = PreviewSettings()
        let goals = shape("neighbour-goals", in: preview)
        preview.render(layers(), image: nil, on: screen, style: style, theme: .default)
        precondition(goals.path != nil && goals.lineWidth < style.borderWidth, "A neighbour's line is as heavy as the destination's")
        precondition(goals.fillColor!.alpha < style.opacity / 2, "A neighbour's fill is as strong as the destination's")
        let order = preview.root.sublayers!.compactMap(\.name)
        precondition(order == ["neighbour-dimming", "neighbour-goals", "destination-fill", "current-window-outline"], "Drawn in the wrong order")
        preview.render(layers(), image: nil, on: screen, style: style, theme: .default, reduceTransparency: true)
        precondition(goals.fillColor == nil && goals.strokeColor!.alpha == 1, "Reduce Transparency left a see-through fill")
        let width = goals.lineWidth
        preview.render(layers(), image: nil, on: screen, style: style, theme: .default, increaseContrast: true)
        precondition(goals.lineWidth > width, "Increase Contrast changed nothing")
        // A swap: the neighbour goes where the window is now.
        for contrast in [false, true] {
            preview.render(layers(goals: [current]), image: nil, on: screen, style: style, theme: .default, increaseContrast: contrast)
            let outline = shape("current-window-outline", in: preview)
            let gap = goals.path!.boundingBox.minX - outline.path!.boundingBox.minX - (goals.lineWidth + outline.lineWidth) / 2 - 3
            precondition(gap >= 0, "The neighbour's outline is under the window's")
        }
        return 7
    }

    private static func layersAreReusedAndStill() -> Int {
        let preview = PreviewLayer()
        preview.layout(bounds: screen, scale: 2)
        let before = preview.root.sublayers!.map(ObjectIdentifier.init)
        for width in stride(from: 300.0, to: 900, by: 50) {
            let goals = [CGRect(x: width, y: 0, width: 200, height: 900), CGRect(x: width + 200, y: 0, width: 200, height: 900)]
            preview.render(layers(goals: goals), image: nil, on: screen, style: PreviewSettings(), theme: .default)
        }
        precondition(preview.root.sublayers!.map(ObjectIdentifier.init) == before, "Layers were added or replaced")
        for name in ["neighbour-goals", "current-window-outline"] {
            precondition(shape(name, in: preview).animationKeys()?.isEmpty != false, "\(name) moves, whatever Reduce Motion says")
        }
        preview.render(layers(nil, goals: []), image: nil, on: screen, style: PreviewSettings(), theme: .default)
        precondition(shape("neighbour-goals", in: preview).path == nil && shape("current-window-outline", in: preview).path == nil)
        return 4
    }

    /// A window leaves one display for another: each shows the neighbours on it, a portrait one included.
    private static func eachDisplayDrawsItsOwn() -> Int {
        let portrait = CGRect(x: 1440, y: 0, width: 900, height: 1440)
        let there = CGRect(x: 1440, y: 0, width: 900, height: 700)
        let layers = PreviewLayers(frame: CGRect(x: 1440, y: 700, width: 900, height: 740), label: nil, dimRects: [], fromOutline: current,
                                   neighbourGoals: [screen, there], style: .tint, animate: false, springResponse: 0)
        for (display, expected) in [(screen, screen), (portrait, there.offsetBy(dx: -1440, dy: 0))] {
            let preview = PreviewLayer()
            preview.layout(bounds: CGRect(origin: .zero, size: display.size), scale: 2)
            preview.render(layers, image: nil, on: display, style: PreviewSettings(), theme: .default)
            let goals = shape("neighbour-goals", in: preview)
            let drawn = goals.path!.boundingBox.insetBy(dx: -(goals.lineWidth + 3) / 2, dy: -(goals.lineWidth + 3) / 2)
            precondition(drawn == expected, "Drew \(drawn), not \(expected)")
        }
        return 2
    }

    private static func measureCost() {
        let preview = PreviewLayer()
        preview.layout(bounds: screen, scale: 2)
        let clock = ContinuousClock()
        var times = (0..<4000).map { index in
            let layers = layers(goals: [goal.offsetBy(dx: CGFloat(index % 7), dy: 0)])
            return clock.measure { preview.render(layers, image: nil, on: screen, style: PreviewSettings(), theme: .default) }
        }
        times.sort()
        print("INFO: drawing one changed selection: median \(times[2000]), 99th percentile \(times[3960])")
    }

    // MARK: - Pictures

    private static func save(_ folder: URL) throws {
        for (name, dark) in [("light", false), ("dark", true)] {
            for (action, target) in [("wider", CGRect(x: 0, y: 0, width: 1160, height: 1080)), ("swap", CGRect(x: 960, y: 0, width: 960, height: 1080))] {
                let image = picture(dark: dark, target: target)
                let file = folder.appending(path: "snap-preview-\(action)-\(name).png")
                guard !FileManager.default.fileExists(atPath: file.path) else { throw CocoaError(.fileWriteFileExists) }
                try image.representation(using: .png, properties: [:])!.write(to: file)
                print("Picture: \(file.path)")
            }
        }
    }

    /// Two tiled windows on a sample desktop, the left one about to move: the real Ring and preview layers over stand-ins.
    private static func picture(dark: Bool, target: CGRect) -> NSBitmapImageRep {
        let theme = Theme.default
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let display = DisplayContext(id: DisplayID(vendor: 1, model: 1, serial: 1, uuid: nil), visibleFrame: screen,
                                     range: ColumnRange(minCols: 2, maxCols: 3, defaultCols: 2, maxRows: 2, isPortrait: false),
                                     profile: DisplayProfile(columns: 3, gap: 8))
        let usable = GridGeometry.usableFrame(screen, profile: display.profile)
        let start = GridGeometry.frame(for: .leftHalf, display: display, current: .zero)
        let beside = GridGeometry.frame(for: .rightHalf, display: display, current: .zero)
        let goal = target.intersection(usable)
        var around = SnapSurroundings(current: start)
        var limits = WindowSizeLimits()
        limits.saw(.zero)  // it has been small before
        around.groups[display.id.storageKey] = .init(neighbours: [.init(frame: beside, limits: limits)], holdsWindow: true)
        let index = target.minX == 0 ? 6 : 2
        var settings = PreviewSettings()
        settings.labelShowsSlot = false
        let layers = PreviewModel.layers(
            PreviewInput(target: goal, current: start, neighbours: [beside], neighbourGoals: around.neighbourGoals(for: goal, displays: [display]),
                         selection: .wedge(index: index, action: index == 6 ? .leftHalf : .rightHalf), reduceMotion: true),
            settings: settings)
        precondition(layers.neighbourGoals.count == 1)

        let desktop = CALayer()
        desktop.frame = screen
        desktop.addSublayer(wallpaper(screen, dark: dark))
        for frame in [beside, start] { desktop.addSublayer(window(frame, dark: dark)) }
        let preview = PreviewLayer()
        preview.layout(bounds: screen, scale: 2)
        preview.render(layers, image: nil, on: screen, style: PreviewSettings(), theme: theme)
        desktop.addSublayer(preview.root)
        let ring = RingLayer(), centre = CGPoint(x: 560, y: 300)
        let backing = CAShapeLayer()
        backing.path = RingGeometry.path(center: centre, ring: .default)
        backing.fillColor = HexColor.cgColor(theme.ring.fillHex)
        desktop.addSublayer(backing)
        ring.configure(bounds: screen, center: centre, ring: .default, theme: theme, scale: 2, reduceMotion: true)
        ring.setActive(index)
        desktop.addSublayer(ring.root)
        return bitmap(screen.size, background: CGColor(gray: 0, alpha: 1)) { desktop.render(in: $0) }
    }

    static func wallpaper(_ screen: CGRect, dark: Bool) -> CALayer {
        let wallpaper = CAGradientLayer()
        wallpaper.frame = screen
        wallpaper.colors = dark ? [CGColor(red: 0.07, green: 0.09, blue: 0.2, alpha: 1), CGColor(red: 0.25, green: 0.13, blue: 0.3, alpha: 1)]
            : [CGColor(red: 0.72, green: 0.85, blue: 0.97, alpha: 1), CGColor(red: 0.98, green: 0.9, blue: 0.82, alpha: 1)]
        return wallpaper
    }

    static func window(_ frame: CGRect, dark: Bool) -> CALayer {
        let window = CALayer()
        window.frame = frame
        window.cornerRadius = 10
        window.masksToBounds = true
        window.backgroundColor = CGColor(gray: dark ? 0.13 : 1, alpha: 1)
        let bar = CALayer()
        bar.frame = CGRect(x: 0, y: frame.height - 36, width: frame.width, height: 36)
        bar.backgroundColor = CGColor(gray: dark ? 0.2 : 0.93, alpha: 1)
        window.addSublayer(bar)
        for (index, colour) in ["#FF5F57", "#FEBC2E", "#28C840"].enumerated() {
            let light = CALayer()
            light.frame = CGRect(x: 14 + index * 20, y: 12, width: 12, height: 12)
            light.cornerRadius = 6
            light.backgroundColor = HexColor.cgColor(colour)
            bar.addSublayer(light)
        }
        for line in 0..<18 {
            let text = CALayer()
            text.frame = CGRect(x: 40, y: frame.height - 90 - CGFloat(line) * 40, width: (frame.width - 80) * [0.9, 0.7, 0.82][line % 3], height: 10)
            text.cornerRadius = 5
            text.backgroundColor = CGColor(gray: dark ? 0.32 : 0.85, alpha: 1)
            window.addSublayer(text)
        }
        return window
    }

    // MARK: - Pixels

    static func bitmap(_ size: CGSize, background: CGColor, draw: (CGContext) -> Void) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
        context.setFillColor(background)
        context.fill(CGRect(origin: .zero, size: size))
        draw(context)
        return rep
    }

    private static func luminance(_ image: NSBitmapImageRep, _ x: Int, _ y: Int) -> Double {
        var pixel = [Int](repeating: 0, count: 4)
        image.getPixel(&pixel, atX: x, y: y)
        let linear = pixel.map { value -> Double in
            let v = Double(value) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    private static func ratio(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
}
