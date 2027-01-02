import AppKit
import QuartzCore
import TesseraCore

/// Owns one reusable non-activating panel per display plus a HUD panel.
///
/// Each display panel is two views: a vibrant material cut to the ring's shape (the same `NSVisualEffectView`
/// the system uses for HUDs, so the ring picks up whatever is behind it), and a layer-hosting canvas above it
/// for the grid, the preview and the ring's paint. The hot path (`update`) is Core Animation only.
@MainActor
final class OverlayController {
    /// Layers drawn on one display's panel. All coordinates are panel-local, AppKit orientation.
    @MainActor
    private final class Scene {
        let panel: NSPanel
        let material = NSVisualEffectView()
        let canvas = NSView()
        let gridHalo = CAShapeLayer()
        /// Cells outside the pointed span, faint.
        let grid = CAShapeLayer()
        /// Cells inside the pointed span, outlined in the accent colour on top of the preview.
        let gridActive = CAShapeLayer()
        var numbers: [CATextLayer] = []
        let preview = PreviewLayer()
        let ring = RingLayer()
        let caption = RingCaptionLayer()
        var gridKey: GridKey?
        var ringVisible = true

        init(frame: CGRect) {
            panel = OverlayController.makePanel(frame: frame)
            material.material = .hudWindow
            material.blendingMode = .behindWindow
            material.state = .active
            material.isHidden = true
            canvas.wantsLayer = true
            canvas.layer = CALayer()
            canvas.autoresizingMask = [.width, .height]
            canvas.frame = CGRect(origin: .zero, size: frame.size)
            panel.contentView?.addSubview(material)
            panel.contentView?.addSubview(canvas)
            let root = canvas.layer
            root?.addSublayer(gridHalo)
            root?.addSublayer(grid)
            root?.addSublayer(preview.root)
            root?.addSublayer(gridActive)
            root?.addSublayer(ring.root)
            root?.addSublayer(caption.root)
            // A dark halo under every light stroke keeps the grid legible on light wallpapers.
            gridHalo.strokeColor = CGColor(gray: 0, alpha: 0.3)
            gridHalo.fillColor = nil
            gridHalo.lineWidth = 3
            grid.lineWidth = 1
            gridActive.fillColor = nil
            gridActive.lineWidth = 2
        }

        /// Reuses text layers; extra ones are hidden, not removed.
        func numberLayer(_ i: Int) -> CATextLayer {
            while numbers.count <= i {
                let t = CATextLayer()
                t.font = OverlayController.numberFont
                t.fontSize = OverlayController.numberFont.pointSize
                t.alignmentMode = .center
                t.shadowColor = CGColor(gray: 0, alpha: 1)
                t.shadowOpacity = 0.7
                t.shadowRadius = 2
                t.shadowOffset = .zero
                gridActive.addSublayer(t)
                numbers.append(t)
            }
            return numbers[i]
        }

        var origin: CGPoint { panel.frame.origin }
        var bounds: CGRect { CGRect(origin: .zero, size: panel.frame.size) }
    }

    /// What the grid was last drawn for; redrawn only when the display or pointed span changes.
    private struct GridKey: Equatable {
        let display: DisplayContext
        let span: ColumnSpan
    }

    private var scenes: [DisplayID: Scene] = [:]
    private var theme: Theme = .default
    private var ring: RingSettings = .default
    private var sessionReduceTransparency = false
    private var sessionIncreaseContrast = false
    private var hudPanel: NSPanel?
    private let hudMaterial = NSVisualEffectView()
    private let hudText = NSTextField(labelWithString: "")
    private var hudTask: Task<Void, Never>?

    private static let hudFont = NSFont.systemFont(ofSize: 15, weight: .semibold)
    fileprivate static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold)

    init() {}

    /// Build reusable panels while hidden, after the event tap and startup are ready.
    func prewarm(displays: [DisplayContext]) {
        for display in displays where scenes[display.id] == nil {
            scenes[display.id] = Scene(frame: Self.screen(for: display)?.frame ?? display.visibleFrame)
        }
        if hudPanel == nil { hudPanel = makeHUDPanel(frame: CGRect(x: 0, y: 0, width: 1, height: 1)) }
    }

    // MARK: Session

    /// Use a single owner at a seam, including the outermost pixel of an isolated display.
    static func captionOwner(at origin: CGPoint, frames: [CGRect]) -> Int? {
        frames.firstIndex {
            origin.x >= $0.minX && origin.x < $0.maxX && origin.y >= $0.minY && origin.y < $0.maxY
        } ?? frames.firstIndex {
            origin.x >= $0.minX && origin.x <= $0.maxX && origin.y >= $0.minY && origin.y <= $0.maxY
        }
    }

    /// `origin` is the cursor at open time, in global AppKit coordinates. `theme.preview` supplies
    /// preview styling, so pass the user's current `PreviewSettings` inside the theme.
    /// `showsRing` false leaves only the window preview, for a window dragged by hand.
    func show(origin: CGPoint, displays: [DisplayContext], ring: RingSettings, theme: Theme,
              reduceMotion: Bool = OverlayAccessibility.shared.reduceMotion, showsRing: Bool = true) {
        self.theme = theme
        self.ring = ring
        let reduceTransparency = OverlayAccessibility.shared.reduceTransparency
        let increaseContrast = OverlayAccessibility.shared.increaseContrast
        sessionReduceTransparency = reduceTransparency
        sessionIncreaseContrast = increaseContrast
        let live = Set(displays.map(\.id))
        for (id, scene) in scenes where !live.contains(id) {
            scene.panel.close()
            scenes[id] = nil
        }

        let orbitExtent = max(RingGeometry.extent(ring), RingGeometry.orbitRadius(ring) + 16)
        let screens = displays.map { Self.screen(for: $0) }
        let frames = displays.indices.map { screens[$0]?.frame ?? displays[$0].frame }
        let captionOwner = Self.captionOwner(at: origin, frames: frames)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, display) in displays.enumerated() {
            let screen = screens[index]
            let frame = frames[index]
            let scale = screen?.backingScaleFactor ?? 2
            let scene = scenes[display.id] ?? Scene(frame: frame)
            scenes[display.id] = scene
            if scene.panel.frame != frame { scene.panel.setFrame(frame, display: false) }

            let bounds = scene.bounds
            for layer in [scene.grid, scene.gridHalo, scene.gridActive] {
                layer.frame = bounds
                layer.contentsScale = scale
                layer.path = nil
            }
            for t in scene.numbers {
                t.contentsScale = scale
                t.isHidden = true
            }
            scene.gridActive.strokeColor = HexColor.cgColor(theme.accentHex)
            scene.gridKey = nil
            scene.preview.layout(bounds: bounds, scale: scale)
            scene.preview.clear()
            let center = CGPoint(x: origin.x - scene.origin.x, y: origin.y - scene.origin.y)
            let visibleBounds = display.visibleFrame.offsetBy(dx: -scene.origin.x, dy: -scene.origin.y)
            let ringVisible = showsRing && bounds.insetBy(dx: -orbitExtent, dy: -orbitExtent).contains(center)
            scene.ringVisible = ringVisible
            if ringVisible {
                scene.ring.configure(bounds: bounds, center: center, ring: ring, theme: theme, scale: scale,
                                     reduceMotion: reduceMotion, reduceTransparency: reduceTransparency,
                                     increaseContrast: increaseContrast)
                if index == captionOwner {
                    scene.caption.configure(bounds: bounds, center: center, ring: ring, theme: theme, scale: scale,
                                            visibleBounds: visibleBounds, reduceTransparency: reduceTransparency,
                                            increaseContrast: increaseContrast)
                } else {
                    scene.caption.root.isHidden = true
                }
                Self.layoutMaterial(scene.material, center: center, ring: ring, theme: theme,
                                    reduceTransparency: reduceTransparency)
            } else {
                scene.ring.clear()
                scene.ring.root.isHidden = true
                scene.caption.root.isHidden = true
                scene.material.isHidden = true
            }
            // Cells outside the pointed span stay faint; the picked ones are outlined in the accent colour.
            scene.grid.strokeColor = HexColor.cgColor(theme.ring.gridHex, alpha: increaseContrast ? 0.45 : 0.28)
            scene.grid.fillColor = HexColor.cgColor(theme.ring.gridHex, alpha: 0.03)
            // A dark grid colour gets a light halo, a light one a dark halo.
            scene.gridHalo.strokeColor = CGColor(gray: HexColor.isLight(theme.ring.gridHex) ? 0 : 1, alpha: 0.3)
            scene.panel.orderFrontRegardless()
        }
        CATransaction.commit()
    }

    /// Hot path: called on every mouse move while the menu is open.
    func update(
        selection: Selection, layers: PreviewLayers?, image: CGImage?,
        displays: [DisplayContext], pointMode: Bool, cancelling: Bool,
        keyboard: Bool = false, keyboardEnabled: Bool = true, tapToTile: Bool = false, hasMoved: Bool = false,
        reduceMotion: Bool = false
    ) {
        let activeWedge: Int? = switch selection {
        case .wedge(let index, _): index
        default: nil
        }
        let spanKey: GridKey? = switch selection {
        case .span(let id, let span):
            displays.first { $0.id == id }.map { GridKey(display: $0, span: span) }
        default: nil
        }
        let visibleLayers = selection == .none ? nil : layers
        let feedback = RingFeedback.make(selection: selection, ring: ring, keyboard: keyboard,
                                         keyboardEnabled: keyboardEnabled, tapToTile: tapToTile,
                                         cancelling: cancelling && hasMoved,
                                         portrait: spanKey?.display.range.isPortrait ?? false)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (id, scene) in scenes {
            if scene.ringVisible {
                if let spanKey {
                    scene.ring.setSpan(spanKey.span, columns: spanKey.display.profile.columns,
                                       portrait: spanKey.display.range.isPortrait)
                } else { scene.ring.setActive(activeWedge) }
                scene.ring.setCancelling(cancelling)
                scene.ring.setPointMode(pointMode)
                scene.caption.render(feedback)
                scene.material.alphaValue = pointMode ? 0.35 : 1
            }
            updateGrid(scene, key: pointMode && ring.showGrid && spanKey?.display.id == id ? spanKey : nil)
            if let visibleLayers {
                scene.preview.render(
                    visibleLayers, image: image, on: scene.panel.frame, style: theme.preview,
                    theme: theme, reduceMotion: reduceMotion,
                    reduceTransparency: sessionReduceTransparency, increaseContrast: sessionIncreaseContrast
                )
            } else {
                scene.preview.clear()
            }
        }
        CATransaction.commit()
    }

    func hide() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for scene in scenes.values {
            scene.panel.orderOut(nil)
            scene.ring.clear()
            scene.preview.clear()
            scene.gridKey = nil
            scene.material.isHidden = true
        }
        CATransaction.commit()
    }

    // MARK: HUD

    /// Shows `text` on the screen under the mouse at `position`, holds it `seconds`, then fades.
    func showHUD(_ text: String, position: HUDPosition = .bottom, seconds: Double = 1.2,
                 appearance: AppearanceMode = .system) {
        hudTask?.cancel()
        hudText.font = Self.hudFont
        hudText.stringValue = text
        hudText.sizeToFit()
        let padding = CGSize(width: 20, height: 10)
        let rawSize = hudText.frame.size
        let mouse = NSEvent.mouseLocation
        let screen = Self.screen(containing: mouse) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 800, height: 600)
        let maxPanelWidth = min(560, max(120, visible.width - 24))
        let panelWidth = min(ceil(rawSize.width) + padding.width * 2, maxPanelWidth)
        let panelHeight = ceil(rawSize.height) + padding.height * 2
        let panelSize = CGSize(width: panelWidth, height: panelHeight)
        let y: CGFloat = switch position {
        case .bottom: visible.minY + visible.height * 0.18
        case .center: visible.midY - panelSize.height / 2
        case .top: visible.maxY - visible.height * 0.18 - panelSize.height
        }
        let frame = CGRect(
            x: visible.midX - panelSize.width / 2, y: y,
            width: panelSize.width, height: panelSize.height
        )

        let panel = hudPanel ?? makeHUDPanel(frame: frame)
        hudPanel = panel
        panel.setFrame(frame, display: false)
        let resolvedAppearance: NSAppearance? = switch appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        hudMaterial.appearance = resolvedAppearance
        hudMaterial.frame = CGRect(origin: .zero, size: panelSize)
        hudMaterial.layer?.cornerRadius = panelSize.height / 2
        let reduceTransparency = OverlayAccessibility.shared.reduceTransparency
        let increaseContrast = OverlayAccessibility.shared.increaseContrast
        let colours = Self.hudColours(in: hudMaterial.effectiveAppearance, reduceTransparency: reduceTransparency,
                                      increaseContrast: increaseContrast)
        hudMaterial.layer?.backgroundColor = colours.background
        hudMaterial.layer?.borderColor = colours.border
        hudMaterial.layer?.borderWidth = increaseContrast ? 1 : 0.5
        hudText.frame = CGRect(x: padding.width, y: padding.height,
                               width: max(1, panelSize.width - padding.width * 2), height: ceil(rawSize.height))
        // Cancel any fade-out animation still running from a previous HUD so the new message stays visible.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.orderFrontRegardless()
        VoiceOverAnnouncement.post(text)

        hudTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let panel = self?.hudPanel else { return }
            if OverlayAccessibility.shared.reduceMotion {
                panel.orderOut(nil)
                return
            }
            await NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                panel.animator().alphaValue = 0
            }
            guard !Task.isCancelled else { return }
            panel.orderOut(nil)
        }
    }

    static func hudColours(in appearance: NSAppearance, reduceTransparency: Bool, increaseContrast: Bool)
        -> (background: CGColor?, border: CGColor) {
        var background: CGColor?
        var border = CGColor(gray: 0, alpha: 0)
        appearance.performAsCurrentDrawingAppearance {
            background = reduceTransparency ? NSColor.windowBackgroundColor.cgColor : nil
            border = NSColor.separatorColor.withAlphaComponent(increaseContrast ? 0.6 : 0.25).cgColor
        }
        return (background, border)
    }

    func hideHUD() {
        hudTask?.cancel()
        hudPanel?.orderOut(nil)
    }

    private func makeHUDPanel(frame: CGRect) -> NSPanel {
        let panel = Self.makePanel(frame: frame)
        hudMaterial.material = .hudWindow
        hudMaterial.blendingMode = .behindWindow
        hudMaterial.state = .active
        hudMaterial.wantsLayer = true
        hudMaterial.layer?.masksToBounds = true
        hudText.font = Self.hudFont
        hudText.textColor = .labelColor
        hudText.alignment = .center
        hudText.lineBreakMode = .byTruncatingTail
        hudMaterial.addSubview(hudText)
        panel.contentView?.addSubview(hudMaterial)
        return panel
    }

    // MARK: Material

    /// Cuts the material to the eight icon tiles (layout pictures only; arrows float bare). A light ring fill gets
    /// the light material, a dark one the dark.
    private static var maskCache: (key: CGSize, image: NSImage)?

    private static func layoutMaterial(_ view: NSVisualEffectView, center: CGPoint, ring: RingSettings, theme: Theme,
                                       reduceTransparency: Bool) {
        let showMaterial = ring.showRing && ring.frosted && ring.iconStyle == .layouts && !reduceTransparency
        guard showMaterial else {
            view.isHidden = true
            return
        }
        let extent = RingGeometry.extent(ring)
        let box = CGRect(x: center.x - extent, y: center.y - extent, width: extent * 2, height: extent * 2)
        view.frame = box
        view.alphaValue = 1  // a session that ended in point mode left it dimmed
        view.appearance = NSAppearance(named: HexColor.isLight(theme.ring.fillHex) ? .aqua : .darkAqua)
        // The mask only depends on the ring's size, so it is drawn once and reused on every open.
        let key = CGSize(width: ring.radius, height: ring.thickness)
        if maskCache?.key != key {
            let path = RingGeometry.path(center: CGPoint(x: extent, y: extent), ring: ring)
            let image = NSImage(size: box.size, flipped: false) { _ in
                NSColor.black.setFill()
                NSBezierPath(cgPath: path).fill()
                return true
            }
            maskCache = (key, image)
        }
        if view.maskImage !== maskCache?.image { view.maskImage = maskCache?.image }
        view.isHidden = false
    }

    // MARK: Grid

    private func updateGrid(_ scene: Scene, key: GridKey?) {
        guard key != scene.gridKey else { return }
        scene.gridKey = key
        guard let key else {
            scene.grid.path = nil
            scene.gridHalo.path = nil
            scene.gridActive.path = nil
            for t in scene.numbers { t.isHidden = true }
            return
        }
        let paths = Self.gridPaths(for: key.display, span: key.span, ring: ring, offset: scene.origin)
        scene.grid.path = paths.faint
        let halo = CGMutablePath()
        halo.addPath(paths.faint)
        halo.addPath(paths.active)
        scene.gridHalo.path = halo
        scene.gridActive.path = paths.active

        let columns = ring.showColumnNumbers ? paths.columns : []
        let accent = HexColor.cgColor(theme.accentHex)
        for (i, cell) in columns.enumerated() {
            let t = scene.numberLayer(i)
            let text = "\(i + 1)"
            if t.string as? String != text { t.string = text }
            t.foregroundColor = key.span.columns.contains(i) ? accent : CGColor(gray: 1, alpha: 0.75)
            let height = ceil(Self.numberFont.ascender - Self.numberFont.descender)
            t.frame = CGRect(x: cell.minX, y: cell.maxY - 12 - height, width: cell.width, height: height)
            t.isHidden = false
        }
        for t in scene.numbers.dropFirst(columns.count) { t.isHidden = true }
    }

    // MARK: Panels

    static func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.screens.first {
            let f = $0.frame
            return point.x >= f.minX && point.x <= f.maxX && point.y >= f.minY && point.y <= f.maxY
        }
    }

    private static func screen(for display: DisplayContext) -> NSScreen? {
        let center = CGPoint(x: display.visibleFrame.midX, y: display.visibleFrame.midY)
        return screen(containing: center)
    }

    static func makePanel(frame: CGRect) -> NSPanel {
        let panel = NSPanel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.level = .screenSaver
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false  // Tessera is an accessory app and is never active.
        panel.animationBehavior = .none
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.autoresizingMask = [.width, .height]
        panel.contentView = view
        return panel
    }
}
