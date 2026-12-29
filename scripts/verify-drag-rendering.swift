import AppKit
import TesseraCore

/// What a window dragged by hand shows before it is dropped, drawn by the production `PreviewLayer`.
extension VerifyPreviewRendering {
    private static let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    private static let display = DisplayContext(
        id: DisplayID(vendor: 1, model: 1, serial: 1, uuid: nil), visibleFrame: screen,
        range: ColumnRange(minCols: 2, maxCols: 3, defaultCols: 2, maxRows: 2, isPortrait: false), profile: DisplayProfile(columns: 3, gap: 8))

    static func runDrags(pictures: URL?) throws -> Int {
        let usable = GridGeometry.usableFrame(screen, profile: display.profile)
        let wide = CGRect(x: usable.minX, y: usable.minY, width: 1140, height: usable.height)
        let narrow = CGRect(x: wide.maxX + 8, y: usable.minY, width: usable.maxX - wide.maxX - 8, height: usable.height)
        func layers(_ target: CGRect, others: [CGRect], around: [CGRect], name: String? = nil, action: WindowAction = .center) -> PreviewLayers {
            PreviewModel.layers(PreviewInput(target: target, current: nil, neighbours: around, neighbourGoals: others,
                                             selection: .wedge(index: 0, action: action), reduceMotion: true, name: name), settings: PreviewSettings())
        }
        let swap = layers(narrow, others: [wide], around: [narrow], name: "Swap with Notes")
        precondition(swap.frame == narrow && swap.neighbourGoals == [wide] && swap.fromOutline == nil && !swap.animate)
        precondition(swap.label?.hasSuffix("· Swap with Notes") == true, "The label doesn't say it is a swap: \(swap.label ?? "none")")
        func goal(_ action: WindowAction) -> CGRect { GridGeometry.frame(for: action, display: display, current: .zero) }

        guard let pictures else { return 2 }
        // The dragged window is drawn last: it is the front one, under the preview.
        let loose = CGRect(x: 300, y: 180, width: 900, height: 620)
        let scenes: [(String, PreviewLayers, [CGRect], CGPoint)] = [
            ("swap", swap, [narrow, wide.offsetBy(dx: 640, dy: -160)], CGPoint(x: 1230, y: 890)),
            ("left-half", layers(goal(.leftHalf), others: [], around: [loose], action: .leftHalf), [loose, loose.offsetBy(dx: -720, dy: 60)], CGPoint(x: 1, y: 845)),
            ("corner", layers(goal(.topRightQuarter), others: [], around: [], action: .topRightQuarter), [loose, loose.offsetBy(dx: 1150, dy: 300)], CGPoint(x: 1912, y: 1076)),
            ("top", layers(goal(.maximize), others: [], around: [loose], action: .maximize), [loose, loose.offsetBy(dx: 200, dy: 280)], CGPoint(x: 960, y: 1078)),
        ]
        for (appearance, dark) in [("light", false), ("dark", true)] {
            for (name, layers, windows, pointer) in scenes {
                let image = scene(layers, windows: windows, pointer: pointer, dark: dark)
                let file = pictures.appending(path: "drag-\(name)-\(appearance).png")
                guard !FileManager.default.fileExists(atPath: file.path) else { throw CocoaError(.fileWriteFileExists) }
                try image.representation(using: .png, properties: [:])!.write(to: file)
                print("Picture: \(file.path)")
            }
        }
        return 2
    }

    private static func scene(_ layers: PreviewLayers, windows: [CGRect], pointer: CGPoint, dark: Bool) -> NSBitmapImageRep {
        let desktop = CALayer()
        desktop.frame = screen
        desktop.addSublayer(wallpaper(screen, dark: dark))
        for frame in windows { desktop.addSublayer(window(frame, dark: dark)) }
        let preview = PreviewLayer()
        preview.layout(bounds: screen, scale: 2)
        preview.render(layers, image: nil, on: screen, style: PreviewSettings(), theme: .default)
        desktop.addSublayer(preview.root)
        let arrow = CAShapeLayer(), path = CGMutablePath()
        path.addLines(between: [(0, 0), (0, -34), (8, -27), (13, -39), (19, -36), (14, -25), (24, -25)].map { CGPoint(x: pointer.x + $0.0, y: pointer.y + $0.1) })
        path.closeSubpath()
        arrow.path = path
        arrow.fillColor = CGColor(gray: 0, alpha: 1)
        arrow.strokeColor = CGColor(gray: 1, alpha: 1)
        arrow.lineWidth = 2
        desktop.addSublayer(arrow)
        return bitmap(screen.size, background: CGColor(gray: 0, alpha: 1)) { desktop.render(in: $0) }
    }
}
