import AppKit
import QuartzCore
import TesseraCore

/// A light direction palette with an accent arc that follows the selected glyph.
@MainActor
final class RingLayer {
    private final class GlyphLayers {
        let root = CALayer()
        let tint = CAShapeLayer()
        let outline = CAShapeLayer()
        let fill = CAShapeLayer()
        var centre = CGPoint.zero
        var outward = CGVector.zero

        init(index: Int) {
            root.name = "direction-glyph-\(index)"
            outline.name = "glyph-outline"
            fill.name = "glyph-fill"
            for layer in [tint, outline, fill] { root.addSublayer(layer) }
            outline.fillColor = nil
            outline.lineJoin = .round
            outline.lineCap = .round
            tint.shadowOpacity = 0.18
            tint.shadowRadius = 3
            tint.shadowOffset = .zero
            outline.shadowOpacity = 0.5
            outline.shadowRadius = 1.5
            outline.shadowOffset = .zero
        }

        func position(lift: CGFloat) -> CGPoint {
            CGPoint(x: centre.x + outward.dx * lift, y: centre.y + outward.dy * lift)
        }
    }

    let root = CALayer()
    private let boundaryHalo = CAShapeLayer()
    private let boundary = CAShapeLayer()
    private let orbitTail = CAShapeLayer()
    private let orbitMarker = CAShapeLayer()
    /// The centre remains the cancellation area.
    private let cancelMark = CAShapeLayer()
    private let hub = RingHubLayer()
    private let glyphs = (0..<RingMotion.count).map(GlyphLayers.init)
    private var settings = RingSettings.default
    private var glyphGeometry: RingSettings?
    private var animate = false
    private var cancelling = false
    private var pointMode = false
    private var spanVisible = false
    private var motion = RingMotion()
    private var stroke = CGColor(gray: 1, alpha: 1)
    private var quietStroke = CGColor(gray: 1, alpha: 0.65)
    private var quietFill = CGColor(gray: 1, alpha: 0.28)
    private var accent = CGColor(gray: 1, alpha: 1)
    private var increaseContrast = false

    init() {
        for layer in [boundaryHalo, boundary] { root.addSublayer(layer) }
        for glyph in glyphs { root.addSublayer(glyph.root) }
        for layer in [orbitTail, orbitMarker, cancelMark] { root.addSublayer(layer) }
        root.addSublayer(hub.root)
        orbitMarker.name = "orbit-marker"
        orbitTail.name = "orbit-tail"
        for layer in [orbitMarker, orbitTail] {
            layer.lineCap = .round
            layer.fillColor = nil
        }
        orbitMarker.lineWidth = 4
        orbitTail.lineWidth = 2
        cancelMark.lineCap = .round
        boundary.fillColor = nil
        boundary.lineWidth = 1.5
        boundary.lineDashPattern = [4, 5]
        boundaryHalo.fillColor = nil
        boundaryHalo.lineWidth = 3
        boundaryHalo.lineDashPattern = [4, 5]
        boundaryHalo.strokeColor = CGColor(gray: 0, alpha: 0.35)
    }

    /// `center` is in this layer's local coordinates (AppKit orientation, y up).
    func configure(bounds: CGRect, center: CGPoint, ring: RingSettings, theme: Theme, scale: CGFloat,
                   reduceMotion: Bool = OverlayAccessibility.shared.reduceMotion,
                   reduceTransparency: Bool = false, increaseContrast: Bool = false) {
        settings = ring
        animate = ring.selectionMotionEnabled && !reduceMotion && ring.showRing
        self.increaseContrast = increaseContrast
        stroke = HexColor.cgColor(theme.ring.strokeHex)
        quietStroke = HexColor.cgColor(theme.ring.strokeHex, alpha: increaseContrast ? 0.85 : 0.65)
        quietFill = HexColor.cgColor(theme.ring.strokeHex, alpha: increaseContrast ? 0.42 : 0.28)
        accent = HexColor.cgColor(theme.accentHex)
        let tint = HexColor.cgColor(theme.ring.fillHex, alpha: reduceTransparency ? 1 : theme.ring.opacity)
        let shadow = CGColor(gray: HexColor.isLight(theme.ring.strokeHex) ? 0 : 1, alpha: 1)

        for layer in [root, boundary, boundaryHalo, cancelMark] {
            layer.frame = bounds
            layer.contentsScale = scale
        }
        for (index, glyph) in glyphs.enumerated() {
            let rect = RingGeometry.glyphRect(index: index, center: center, ring: ring, aspect: 1.6)
            let canvas = rect.insetBy(dx: -6, dy: -6)
            glyph.root.transform = CATransform3DIdentity
            glyph.root.frame = canvas
            glyph.root.contentsScale = scale
            glyph.centre = glyph.root.position
            let theta = .pi / 2 - CGFloat(index) * .pi / 4
            glyph.outward = CGVector(dx: cos(theta), dy: sin(theta))
            for layer in [glyph.tint, glyph.outline, glyph.fill] {
                layer.frame = glyph.root.bounds
                layer.contentsScale = scale
            }
            if glyphGeometry != ring {
                let localCanvas = RingGeometry.glyphRect(index: index, center: .zero, ring: ring, aspect: 1.6)
                    .insetBy(dx: -6, dy: -6)
                var offset = CGAffineTransform(translationX: -localCanvas.minX, y: -localCanvas.minY)
                let paths = Self.glyphPaths(ring: ring, center: .zero, aspect: 1.6, only: index)
                glyph.tint.path = ring.iconStyle == .layouts
                    ? RingGeometry.tilePath(index: index, center: .zero, ring: ring).copy(using: &offset) : nil
                glyph.tint.shadowPath = glyph.tint.path
                glyph.outline.path = paths?.outlines.copy(using: &offset)
                // A filled silhouette would change the shadow beneath an outline-only glyph.
                glyph.outline.shadowPath = glyph.outline.path?.copy(strokingWithWidth: 2.4, lineCap: .round,
                                                                    lineJoin: .round, miterLimit: 0)
                glyph.fill.path = paths?.fills.copy(using: &offset)
            }
            glyph.tint.fillColor = tint
            glyph.tint.shadowColor = CGColor(gray: 0, alpha: 1)
            glyph.outline.shadowColor = shadow
        }
        glyphGeometry = ring
        let orbitRadius = RingGeometry.orbitRadius(ring)
        configureArc(orbitMarker, center: center, radius: orbitRadius, span: 0.205, scale: scale)
        configureArc(orbitTail, center: center, radius: orbitRadius, span: 0.115, scale: scale)
        hub.configure(bounds: bounds, center: center, ring: ring, theme: theme, scale: scale)

        let flick = CGFloat(ring.flickDistance)
        let circle = ring.showBoundary && ring.directions && ring.pointing
            ? CGPath(ellipseIn: CGRect(x: center.x - flick, y: center.y - flick, width: flick * 2, height: flick * 2), transform: nil)
            : nil
        boundary.path = circle
        boundaryHalo.path = circle
        boundary.strokeColor = HexColor.cgColor(theme.ring.strokeHex, alpha: 0.55)
        cancelMark.path = CGPath(ellipseIn: CGRect(x: center.x - 1.25, y: center.y - 1.25, width: 2.5, height: 2.5), transform: nil)
        cancelMark.fillColor = HexColor.cgColor(theme.ring.strokeHex, alpha: 0.8)
        root.isHidden = !ring.showRing
        clear()
    }

    func setActive(_ requested: Int?) {
        let index = requested.flatMap { glyphs.indices.contains($0) ? $0 : nil }
        let time = CACurrentMediaTime()
        guard motion.select(index, at: time) || spanVisible else { return }
        spanVisible = false
        let action = index.flatMap { settings.wedges.indices.contains($0) ? settings.wedges[$0] : nil }
        hub.select(action.map(Self.unitRect))
        hub.root.isHidden = true
        for (id, glyph) in glyphs.enumerated() { style(glyph, selected: id == index) }
        updateMotion(at: time)
    }

    /// True while the cursor is in the empty middle, where releasing cancels.
    func setCancelling(_ on: Bool) {
        guard on != cancelling else { return }
        cancelling = on
        cancelMark.opacity = on ? 1 : 0.35
    }

    func setPointMode(_ on: Bool) {
        guard on != pointMode else { return }
        pointMode = on
        if on, motion.active != nil { clearDirections() }
        let opacity: Float = on ? 0.25 : 1
        for glyph in glyphs { glyph.root.opacity = opacity }
        for layer in [boundary, boundaryHalo] { layer.opacity = opacity }
    }

    func setSpan(_ span: ColumnSpan, columns: Int, portrait: Bool = false) {
        if !spanVisible { clearDirections() }
        spanVisible = true
        hub.root.isHidden = false
        let count = CGFloat(max(columns, 1))
        if portrait {
            hub.select(CGRect(x: 0, y: 1 - CGFloat(span.columns.upperBound + 1) / count,
                              width: 1, height: CGFloat(span.columns.count) / count))
            return
        }
        let y: CGFloat = span.band == .top ? 0.5 : 0
        hub.select(CGRect(x: CGFloat(span.columns.lowerBound) / count, y: y,
                          width: CGFloat(span.columns.count) / count, height: span.band == .full ? 1 : 0.5))
    }

    func clear() {
        clearDirections()
        spanVisible = false
        hub.select(nil)
        hub.root.isHidden = true
        setPointMode(false)
        setCancelling(false)
        cancelMark.opacity = 0.35
    }

    private func clearDirections() {
        motion = RingMotion()
        for glyph in glyphs {
            glyph.root.removeAllAnimations()
            glyph.root.transform = CATransform3DIdentity
            glyph.root.position = glyph.centre
            style(glyph, selected: false)
        }
        for layer in [orbitMarker, orbitTail] {
            layer.removeAllAnimations()
            layer.isHidden = true
        }
    }

    private func style(_ glyph: GlyphLayers, selected: Bool) {
        let arrows = settings.iconStyle == .arrows
        glyph.outline.lineWidth = (arrows ? 1.8 : 1.25) + (selected ? 0.25 : 0) + (increaseContrast ? 0.35 : 0)
        glyph.outline.strokeColor = selected ? (arrows ? accent : stroke) : quietStroke
        glyph.fill.fillColor = selected ? accent : quietFill
    }

    private func configureArc(_ layer: CAShapeLayer, center: CGPoint, radius: CGFloat, span: CGFloat, scale: CGFloat) {
        let half = radius + 4
        layer.transform = CATransform3DIdentity
        layer.frame = CGRect(x: center.x - half, y: center.y - half, width: 2 * half, height: 2 * half)
        layer.contentsScale = scale
        layer.strokeColor = accent
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: half, y: half), radius: radius,
                    startAngle: .pi / 2 - span / 2, endAngle: .pi / 2 + span / 2, clockwise: false)
        layer.path = path
    }

    private static func animate(_ layer: CALayer, property: String, name: String, values: [Any]) {
        let keyframes = CAKeyframeAnimation(keyPath: property)
        keyframes.values = values
        keyframes.duration = RingMotion.sampleDuration
        keyframes.calculationMode = .linear
        layer.add(keyframes, forKey: name)
    }

    private func updateMotion(at time: Double) {
        let times = animate ? (0...RingMotion.sampleCount).map { time + Double($0) * RingMotion.sampleDuration / Double(RingMotion.sampleCount) } : []
        for (index, glyph) in glyphs.enumerated() {
            let poses = times.map { motion.glyph(index, at: $0) }
            let settled = poses.last ?? RingMotion.Glyph(scale: 1, lift: 0)
            glyph.root.transform = CATransform3DMakeScale(settled.scale, settled.scale, 1)
            glyph.root.position = glyph.position(lift: settled.lift)
            glyph.root.removeAnimation(forKey: "ripple-scale")
            glyph.root.removeAnimation(forKey: "ripple-position")
            if poses.contains(where: { $0.scale != settled.scale }) {
                Self.animate(glyph.root, property: "transform.scale", name: "ripple-scale", values: poses.map(\.scale))
            }
            if poses.contains(where: { $0.lift != settled.lift }) {
                Self.animate(glyph.root, property: "position", name: "ripple-position",
                             values: poses.map { NSValue(point: glyph.position(lift: $0.lift)) })
            }
        }

        orbitMarker.removeAnimation(forKey: "orbit-turn")
        orbitTail.removeAllAnimations()
        guard let index = motion.active else {
            orbitMarker.isHidden = true
            orbitTail.isHidden = true
            return
        }
        orbitMarker.isHidden = false
        orbitTail.isHidden = !animate
        let turns = times.compactMap { motion.orbit(at: $0) }
        let rotation = -(turns.last?.angle ?? Double(index)) * .pi / 4
        orbitMarker.transform = CATransform3DMakeRotation(rotation, 0, 0, 1)
        orbitTail.transform = orbitMarker.transform
        orbitTail.opacity = 0
        if let first = turns.first, let last = turns.last, first.angle != last.angle || turns.contains(where: { $0.tailOpacity > 0 }) {
            Self.animate(orbitMarker, property: "transform.rotation.z", name: "orbit-turn", values: turns.map { -$0.angle * .pi / 4 })
            Self.animate(orbitTail, property: "transform.rotation.z", name: "orbit-turn", values: turns.map { -$0.tail * .pi / 4 })
            Self.animate(orbitTail, property: "opacity", name: "orbit-tail-opacity", values: turns.map(\.tailOpacity))
        }
    }
}
