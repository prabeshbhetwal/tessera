import AppKit
import QuartzCore
import TesseraCore

/// Renders one `PreviewLayers` value: dimmed neighbours, outlines of where they will move, dashed "from" outline,
/// tinted frame with border, an optional image (window snapshot or app icon), and a label pill. Pure Core Animation.
@MainActor
final class PreviewLayer {
    let root = CALayer()
    private let dim = CAShapeLayer()
    private let goalsHalo = CAShapeLayer()
    private let goals = CAShapeLayer()
    private let fromOutlineHalo = CAShapeLayer()
    private let fromOutline = CAShapeLayer()
    private let fill = CALayer()
    /// Window snapshot (letterboxed to the frame) or app icon (centred). Full opacity, above the tint.
    private let image = CALayer()
    private let border = CALayer()
    private let pill = CALayer()
    private let text = CATextLayer()
    private var hasFrame = false

    private struct RenderKey: Equatable {
        let layers: PreviewLayers
        let frame: CGRect
        let style: PreviewSettings
        let theme: Theme
        let reduceMotion: Bool
        let reduceTransparency: Bool
        let increaseContrast: Bool
    }
    private var lastRender: RenderKey?
    private var lastPicture: CGImage?
    private var measuredLabel: (text: String, size: CGSize)?

    // ponytail: no public API exposes a window's corner radius; 10 pt matches macOS 15 windows.
    private static let windowCornerRadius: CGFloat = 10
    private static let labelFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let pillPadding = CGSize(width: 12, height: 6)
    private static let maxIconSide: CGFloat = 96
    private static let imageFade = 0.15

    init() {
        dim.name = "neighbour-dimming"
        goals.name = "neighbour-goals"
        fromOutline.name = "current-window-outline"
        fill.name = "destination-fill"
        for layer in [dim, goalsHalo, goals, fill, image, fromOutlineHalo, fromOutline, border, pill] as [CALayer] {
            root.addSublayer(layer)
        }
        pill.addSublayer(text)
        dim.fillColor = CGColor(gray: 0, alpha: 1)
        for outline in [goalsHalo, goals, fromOutlineHalo, fromOutline] { outline.fillColor = nil }
        fromOutline.lineDashPattern = [8, 5]
        image.masksToBounds = true
        image.contentsGravity = .resizeAspect
        // The border carries a soft shadow so the preview lifts off the windows beneath it.
        border.shadowColor = CGColor(gray: 0, alpha: 1)
        border.shadowOpacity = 0.3
        border.shadowRadius = 8
        border.shadowOffset = CGSize(width: 0, height: -2)
        pill.backgroundColor = CGColor(gray: 0.08, alpha: 0.78)
        pill.borderColor = CGColor(gray: 1, alpha: 0.14)
        pill.borderWidth = 0.5
        text.font = Self.labelFont
        text.fontSize = Self.labelFont.pointSize
        text.foregroundColor = CGColor(gray: 1, alpha: 1)
        text.alignmentMode = .center
        text.truncationMode = .end
        root.isHidden = true
    }

    func layout(bounds: CGRect, scale: CGFloat) {
        lastRender = nil
        lastPicture = nil
        root.frame = bounds
        dim.frame = bounds
        for layer in [goalsHalo, goals, fromOutlineHalo, fromOutline] { layer.frame = bounds }
        for layer in [root, dim, goalsHalo, goals, fromOutlineHalo, fromOutline, fill, image, border, pill, text] as [CALayer] {
            layer.contentsScale = scale
        }
    }

    func clear() {
        lastRender = nil
        lastPicture = nil
        guard !root.isHidden else { return }
        for layer in [fill, image, border, pill] { layer.removeAllAnimations() }
        pill.isHidden = true
        root.isHidden = true
        hasFrame = false
        image.contents = nil
    }

    /// `panelFrame` and all rectangles in `layers` are in global AppKit coordinates.
    /// `theme` supplies every colour: preview, label pill and text, outline and dimming.
    func render(
        _ layers: PreviewLayers, image picture: CGImage?, on panelFrame: CGRect,
        style: PreviewSettings, theme: Theme, reduceMotion: Bool = false,
        reduceTransparency: Bool = false, increaseContrast: Bool = false
    ) {
        let key = RenderKey(layers: layers, frame: panelFrame, style: style, theme: theme,
                            reduceMotion: reduceMotion, reduceTransparency: reduceTransparency, increaseContrast: increaseContrast)
        let picture = layers.style == .tint ? nil : picture
        guard key != lastRender || picture !== lastPicture else { return }
        lastRender = key
        lastPicture = picture
        let showsTarget = panelFrame.intersects(layers.frame)
        let neighbours = layers.dimRects.filter { panelFrame.intersects($0) }
        let current = layers.fromOutline.flatMap { panelFrame.intersects($0) ? $0 : nil }
        let moving = layers.neighbourGoals.filter { panelFrame.intersects($0) }
        guard showsTarget || current != nil || !neighbours.isEmpty || !moving.isEmpty else { return clear() }
        root.isHidden = false
        func local(_ r: CGRect) -> CGRect { r.offsetBy(dx: -panelFrame.minX, dy: -panelFrame.minY) }

        let dimPath = CGMutablePath()
        for r in neighbours { dimPath.addRect(local(r)) }
        dim.path = dimPath
        dim.fillColor = HexColor.cgColor(theme.dimHex)
        dim.opacity = Float(style.dimStrength)
        let radius = style.useWindowCornerRadius ? Self.windowCornerRadius : CGFloat(style.cornerRadius)
        let extra: CGFloat = increaseContrast ? 1 : 0
        // Dashes on a solid band of the opposite shade, so the window about to move stands out on any wallpaper.
        draw(current.map { [local($0)] } ?? [], radius: Self.windowCornerRadius, line: fromOutline, halo: fromOutlineHalo,
             width: 2.5 + extra, hex: theme.outlineHex, haloAlpha: increaseContrast ? 1 : 0.6)
        // Thinner than the destination's border, with only a hint of its tint and no label: secondary to it.
        // One that takes the moving window's place steps inside its outline, or the two would be drawn as one.
        let step: CGFloat = 7 + extra
        let inside = moving.map { goal in
            let hidden = current.map { $0.insetBy(dx: -step, dy: -step).contains(goal) && goal.insetBy(dx: -step, dy: -step).contains($0) }
            return local(hidden == true ? goal.insetBy(dx: step, dy: step) : goal)
        }
        draw(inside, radius: radius, line: goals, halo: goalsHalo,
             width: 1.5 + extra, hex: theme.previewHex, haloAlpha: increaseContrast ? 1 : 0.45)
        goals.fillColor = reduceTransparency ? nil : HexColor.cgColor(theme.previewHex, alpha: 0.12)

        for layer in [fill, image, border] { layer.isHidden = !showsTarget }
        guard showsTarget else {
            image.contents = nil
            pill.isHidden = true
            hasFrame = false
            return
        }
        let accent = HexColor.cgColor(theme.previewHex)
        let animate = layers.animate && !reduceMotion
        pill.backgroundColor = HexColor.cgColor(theme.labelHex, alpha: reduceTransparency ? 1 : 0.82)
        pill.borderColor = HexColor.cgColor(theme.labelTextHex, alpha: increaseContrast ? 0.35 : 0.14)
        pill.borderWidth = increaseContrast ? 1 : 0.5
        text.foregroundColor = HexColor.cgColor(theme.labelTextHex)

        fill.cornerRadius = radius
        fill.backgroundColor = accent
        fill.opacity = Float(reduceTransparency ? max(style.opacity, 0.35) : style.opacity)
        let shown = picture
        if shown != nil, image.contents == nil, animate {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.duration = Self.imageFade
            image.add(fade, forKey: "fade")
        }
        image.contents = shown
        image.cornerRadius = layers.style == .snapshot ? radius : 0
        border.cornerRadius = radius
        border.borderColor = accent
        border.borderWidth = CGFloat(style.borderWidth) + (increaseContrast ? 1 : 0)

        // First appearance jumps; only later selection changes morph.
        let response: Double? = animate && hasFrame ? layers.springResponse : nil
        let target = local(layers.frame)
        place(fill, target, response)
        place(image, layers.style == .appIcon ? Self.iconFrame(in: target) : target, response)
        place(border, target, response, shadowCornerRadius: radius)
        placeLabel(layers.label, in: target, position: style.labelPosition, response: response)
        hasFrame = true
    }

    /// Strokes `rects` just inside their edges, so none of the line is lost where a window meets the screen's edge.
    private func draw(_ rects: [CGRect], radius: CGFloat, line: CAShapeLayer, halo: CAShapeLayer, width: CGFloat,
                      hex: String, haloAlpha: CGFloat) {
        let haloWidth = width + 3
        let path = CGMutablePath()
        for rect in rects where rect.width > haloWidth && rect.height > haloWidth {
            let inner = rect.insetBy(dx: haloWidth / 2, dy: haloWidth / 2)
            let corner = min(max(0, radius - haloWidth / 2), inner.width / 2, inner.height / 2)
            path.addRoundedRect(in: inner, cornerWidth: corner, cornerHeight: corner)
        }
        line.path = path.isEmpty ? nil : path
        halo.path = line.path
        line.lineWidth = width
        halo.lineWidth = haloWidth
        line.strokeColor = HexColor.cgColor(hex)
        halo.strokeColor = CGColor(gray: HexColor.isLight(hex) ? 0 : 1, alpha: haloAlpha)
    }

    /// Square centred in `frame`, a third of its short side, capped at `maxIconSide`.
    private static func iconFrame(in frame: CGRect) -> CGRect {
        let side = min(maxIconSide, min(frame.width, frame.height) / 3)
        return CGRect(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side)
    }

    private func placeLabel(_ label: String?, in frame: CGRect, position: LabelPosition, response: Double?) {
        guard let label else {
            pill.isHidden = true
            return
        }
        let wasHidden = pill.isHidden
        pill.isHidden = false
        if text.string as? String != label { text.string = label }
        let rawTextSize: CGSize
        if let cached = measuredLabel, cached.text == label {
            rawTextSize = cached.size
        } else {
            let size = (label as NSString).size(withAttributes: [.font: Self.labelFont])
            rawTextSize = CGSize(width: ceil(size.width), height: ceil(size.height))
            measuredLabel = (label, rawTextSize)
        }
        let maxPillWidth = max(60, root.bounds.width - 16)
        let pillSize = CGSize(
            width: min(rawTextSize.width + Self.pillPadding.width * 2, maxPillWidth),
            height: rawTextSize.height + Self.pillPadding.height * 2
        )
        pill.cornerRadius = pillSize.height / 2
        text.frame = CGRect(
            x: Self.pillPadding.width, y: Self.pillPadding.height,
            width: max(1, pillSize.width - Self.pillPadding.width * 2), height: rawTextSize.height
        )
        let centerY = position == .bottom ? frame.minY + pillSize.height / 2 + 16 : frame.midY
        let clampedX = min(max(8, frame.midX - pillSize.width / 2), max(8, root.bounds.maxX - pillSize.width - 8))
        let clampedY = min(max(8, centerY - pillSize.height / 2), max(8, root.bounds.maxY - pillSize.height - 8))
        let pillFrame = CGRect(x: clampedX, y: clampedY, width: pillSize.width, height: pillSize.height)
        place(pill, pillFrame, wasHidden ? nil : response)
    }

    /// Sets the model frame, then springs from the current on-screen (presentation) value so
    /// retargeting mid-flight stays continuous. When `shadowCornerRadius` is provided, updates an explicit
    /// `shadowPath` to avoid offscreen alpha-shadow rasterisation during morphs.
    private func place(_ layer: CALayer, _ frame: CGRect, _ response: Double?, shadowCornerRadius: CGFloat? = nil) {
        let position = CGPoint(x: frame.midX, y: frame.midY)
        let bounds = CGRect(origin: .zero, size: frame.size)
        let nextShadow: CGPath? = shadowCornerRadius.map { r in
            let clamped = min(r, bounds.width / 2, bounds.height / 2)
            return CGPath(roundedRect: bounds, cornerWidth: max(0, clamped), cornerHeight: max(0, clamped), transform: nil)
        }
        guard let response else {
            layer.removeAnimation(forKey: "position")
            layer.removeAnimation(forKey: "bounds")
            layer.removeAnimation(forKey: "shadowPath")
            layer.position = position
            layer.bounds = bounds
            if let nextShadow { layer.shadowPath = nextShadow }
            return
        }
        guard position != layer.position || bounds != layer.bounds else { return }
        let presentation = layer.presentation()
        if position != layer.position {
            let fromPosition = presentation?.position ?? layer.position
            layer.position = position
            layer.add(Self.spring("position", from: NSValue(point: fromPosition), to: NSValue(point: position), response),
                      forKey: "position")
        }
        if bounds != layer.bounds {
            let fromBounds = presentation?.bounds ?? layer.bounds
            layer.bounds = bounds
            layer.add(Self.spring("bounds", from: NSValue(rect: fromBounds), to: NSValue(rect: bounds), response),
                      forKey: "bounds")
            if let nextShadow {
                let fromShadow = presentation?.shadowPath ?? layer.shadowPath
                layer.shadowPath = nextShadow
                if let fromShadow {
                    let animation = CASpringAnimation(perceptualDuration: response, bounce: 0)
                    animation.keyPath = "shadowPath"
                    animation.fromValue = fromShadow
                    animation.toValue = nextShadow
                    animation.duration = animation.settlingDuration
                    layer.add(animation, forKey: "shadowPath")
                }
            }
        }
    }

    private static func spring(_ keyPath: String, from: NSValue, to: NSValue, _ response: Double) -> CASpringAnimation {
        let animation = CASpringAnimation(perceptualDuration: response, bounce: 0)
        animation.keyPath = keyPath
        animation.fromValue = from
        animation.toValue = to
        animation.duration = animation.settlingDuration
        return animation
    }
}
