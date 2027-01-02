import AppKit
import QuartzCore
import SwiftUI
import TesseraCore

/// Where the sample window sits, shared by the SwiftUI sample and the Core Animation one.
enum MotionWindowLayout {
    static func slot(in size: CGSize, right: Bool) -> CGRect {
        let inset = min(12, min(size.width, size.height) / 6)
        let width = max(0, (size.width - 3 * inset) / 2)
        return CGRect(x: right ? size.width - inset - width : inset, y: inset,
                      width: width, height: max(0, size.height - 2 * inset))
    }

    static func window(in size: CGSize) -> CGRect {
        CGRect(x: size.width * 0.25, y: size.height * 0.19, width: size.width * 0.5, height: size.height * 0.62)
    }
}

/// Use the same Core Animation spring and layers as the desktop overlay without opening a panel.
struct DestinationMotionLayer: NSViewRepresentable {
    let theme: Theme
    let right: Bool
    let response: Double
    let jump: Int

    func makeNSView(context: Context) -> SampleView { SampleView() }

    func updateNSView(_ view: SampleView, context: Context) {
        view.theme = theme
        view.right = right
        view.response = response
        view.jump = jump
        view.needsLayout = true
    }

    @MainActor final class SampleView: NSView {
        var theme = Theme.default
        var right = false
        var response = 0.0
        var jump = 0
        private let preview = PreviewLayer()
        private var lastSize = CGSize.zero, lastJump = 0

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.addSublayer(preview.root)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            needsLayout = true
        }

        override func layout() {
            super.layout()
            guard bounds.width > 0, bounds.height > 0 else { return }
            var style = theme.preview
            style.morph = response > 0
            style.springResponse = response
            style.showLabel = false
            style.showNeighbours = false
            let bounds = CGRect(origin: .zero, size: self.bounds.size)
            let selection = Selection.wedge(index: right ? 2 : 6, action: right ? .rightHalf : .leftHalf)
            let example = PreviewModel.layers(
                PreviewInput(target: MotionWindowLayout.slot(in: bounds.size, right: right), current: nil,
                             neighbours: [], selection: selection, reduceMotion: bounds.size != lastSize || jump != lastJump),
                settings: style
            )
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            preview.layout(bounds: bounds, scale: window?.backingScaleFactor ?? 2)
            preview.render(example, image: nil, on: bounds, style: style, theme: theme)
            lastSize = bounds.size
            lastJump = jump
        }
    }
}
