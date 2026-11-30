import AppKit
import QuartzCore
import TesseraCore

/// An unframed display glyph for column selections; never draws a centre card or orbital arc.
@MainActor
final class RingHubLayer {
    let root = CALayer()
    private let screen = CAShapeLayer()
    private let guide = CAShapeLayer()
    private let destination = CAShapeLayer()
    private var screenRect = CGRect.zero
    private var lastRect: CGRect?

    init() {
        root.name = "column-preview"
        destination.name = "destination-preview"
        guide.name = "idle-guide"
        for layer in [screen, guide, destination] { root.addSublayer(layer) }
        screen.fillColor = nil
        screen.lineWidth = 1
        guide.fillColor = nil
        guide.lineWidth = 0.5
    }

    func configure(bounds: CGRect, center: CGPoint, ring: RingSettings, theme: Theme, scale: CGFloat) {
        let radius = CGFloat(ring.radius)
        let size = CGSize(width: radius * 0.82, height: radius * 0.68)
        screenRect = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                            width: size.width, height: size.height)
            .insetBy(dx: size.width * 0.18, dy: size.height * 0.23)
        root.frame = bounds
        root.contentsScale = scale
        for layer in [screen, guide, destination] {
            layer.contentsScale = scale
            layer.frame = bounds
        }
        screen.path = CGPath(roundedRect: screenRect, cornerWidth: 2, cornerHeight: 2, transform: nil)
        screen.strokeColor = HexColor.cgColor(theme.ring.strokeHex, alpha: 0.65)
        destination.fillColor = HexColor.cgColor(theme.accentHex)
        let grid = CGMutablePath()
        grid.move(to: CGPoint(x: screenRect.midX, y: screenRect.minY))
        grid.addLine(to: CGPoint(x: screenRect.midX, y: screenRect.maxY))
        grid.move(to: CGPoint(x: screenRect.minX, y: screenRect.midY))
        grid.addLine(to: CGPoint(x: screenRect.maxX, y: screenRect.midY))
        guide.path = grid
        guide.isHidden = false
        guide.strokeColor = HexColor.cgColor(theme.ring.strokeHex, alpha: 0.18)
        lastRect = nil
        destination.path = nil
        root.isHidden = false
    }

    func select(_ unit: CGRect?) {
        guard unit != lastRect else { return }
        lastRect = unit
        let inset = screenRect.insetBy(dx: 2, dy: 2)
        destination.path = unit.map {
            CGPath(roundedRect: CGRect(x: inset.minX + $0.minX * inset.width,
                                       y: inset.minY + $0.minY * inset.height,
                                       width: inset.width * $0.width, height: inset.height * $0.height),
                   cornerWidth: 1, cornerHeight: 1, transform: nil)
        }
        guide.isHidden = unit != nil
    }
}
