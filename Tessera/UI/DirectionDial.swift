import AppKit
import SwiftUI
import TesseraCore

/// The direction editor uses the same layers and motion timing as a real Ring session.
struct DirectionDial: NSViewRepresentable {
    let ring: RingSettings
    let theme: Theme
    let active: Int
    let focused: Int
    let keyboardFocus: Bool
    var previewSelection: Selection? = nil
    var previewColumns = 4
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> DialView { DialView() }

    func updateNSView(_ view: DialView, context: Context) {
        view.update(ring: ring, theme: theme, active: active, focused: focused,
                    keyboardFocus: keyboardFocus, reduceMotion: reduceMotion,
                    previewSelection: previewSelection, previewColumns: previewColumns)
    }

    @MainActor final class DialView: NSView {
        private let drawing = CALayer()
        private let dial = RingLayer()
        private let focus = CAShapeLayer()
        private var ring = RingSettings.default
        private var theme = Theme.default
        private var reduceMotion = false
        private var active = 0
        private var focused = 0
        private var keyboardFocus = false
        private var previewSelection: Selection?
        private var previewColumns = 4
        private var needsConfiguration = true
        private var lastSize = CGSize.zero
        private var lastScale: CGFloat = 0

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.addSublayer(drawing)
            drawing.addSublayer(dial.root)
            drawing.addSublayer(focus)
            focus.fillColor = nil
        }

        required init?(coder: NSCoder) { nil }

        func update(ring: RingSettings, theme: Theme, active: Int, focused: Int, keyboardFocus: Bool,
                    reduceMotion: Bool, previewSelection: Selection?, previewColumns: Int) {
            var example = ring
            if previewSelection == nil {
                example.showRing = true
                example.showBoundary = false
            }
            needsConfiguration = needsConfiguration || self.ring != example || self.theme != theme || self.reduceMotion != reduceMotion
                || (self.previewSelection == nil) != (previewSelection == nil)
            self.ring = example
            self.theme = theme
            self.reduceMotion = reduceMotion
            self.active = active
            self.focused = focused
            self.keyboardFocus = keyboardFocus
            self.previewSelection = previewSelection
            self.previewColumns = previewColumns
            needsLayout = true
        }

        override func layout() {
            super.layout()
            guard let layout = RingDiagram.layout(for: bounds.size, ring: ring, includesBoundary: previewSelection != nil) else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            let centre = layout.centre
            let scale = (window?.backingScaleFactor ?? 2) * layout.zoom
            if needsConfiguration || lastSize != bounds.size || lastScale != scale {
                drawing.bounds = CGRect(x: 0, y: 0, width: layout.side, height: layout.side)
                drawing.position = CGPoint(x: bounds.midX, y: bounds.midY)
                drawing.setAffineTransform(CGAffineTransform(scaleX: layout.zoom, y: layout.zoom))
                dial.configure(bounds: drawing.bounds, center: centre, ring: ring, theme: theme,
                               scale: scale, reduceMotion: reduceMotion)
                focus.frame = drawing.bounds
                focus.contentsScale = scale
                lastSize = bounds.size
                lastScale = scale
                needsConfiguration = false
            }
            switch previewSelection {
            case let .some(.span(_, span)):
                dial.setSpan(span, columns: previewColumns)
                dial.setPointMode(true)
            case let .some(.wedge(index, _)):
                dial.setActive(index)
                dial.setPointMode(false)
            case .some(.none):
                dial.setActive(nil)
                dial.setPointMode(false)
            case nil:
                dial.setActive(active)
                dial.setPointMode(false)
            }
            // A separate outline marks the direction being edited while hovering another one.
            focus.isHidden = previewSelection != nil || (focused == active && !keyboardFocus)
            focus.path = RingGeometry.tilePath(index: focused, center: centre, ring: ring)
            focus.strokeColor = NSColor.controlAccentColor.cgColor
            focus.lineWidth = keyboardFocus ? 2.2 : 1.4
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            needsLayout = true
        }
    }
}
