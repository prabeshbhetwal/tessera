import SwiftUI

struct SettingsEffectLayout: View {
    struct Spotlight {
        let dim: Color
        let accent: Color
    }

    let screen: CGRect
    let windows: [CGRect]
    var labels: [String] = []
    var spotlight: Spotlight?

    var body: some View {
        Canvas { context, size in
            guard screen.width.isFinite, screen.height.isFinite, screen.width > 0, screen.height > 0 else { return }
            let scale = min(size.width / screen.width, size.height / screen.height)
            let origin = CGPoint(x: (size.width - screen.width * scale) / 2, y: (size.height - screen.height * scale) / 2)
            func map(_ frame: CGRect) -> CGRect {
                CGRect(x: origin.x + (frame.minX - screen.minX) * scale, y: origin.y + (screen.maxY - frame.maxY) * scale,
                       width: frame.width * scale, height: frame.height * scale)
            }
            let backdrop = Path(roundedRect: map(screen), cornerRadius: 4)
            context.fill(backdrop, with: .color(.secondary.opacity(0.15)))
            var cutouts = Path()
            for (index, window) in windows.enumerated() {
                let clipped = screen.intersection(window)
                guard !clipped.isNull, !clipped.isEmpty else { continue }
                let frame = map(clipped)
                let path = Path(roundedRect: frame, cornerRadius: min(3, frame.width / 3, frame.height / 3))
                if spotlight != nil { cutouts.addPath(path) }
                context.fill(path, with: .color(.accentColor.opacity(0.35)))
                context.stroke(path, with: .color(.accentColor.opacity(0.70)), lineWidth: 1)
                if labels.indices.contains(index), frame.width > 10, frame.height > 10 {
                    context.draw(Text(labels[index]).font(.caption2.weight(.semibold)), at: CGPoint(x: frame.midX, y: frame.midY))
                }
            }
            if let spotlight {
                let holes = Path(cutouts.cgPath.normalized(using: .winding))
                var shade = backdrop
                shade.addPath(holes)
                context.fill(shade, with: .color(spotlight.dim), style: FillStyle(eoFill: true))
                context.stroke(holes, with: .color(spotlight.accent), lineWidth: 1)
            }
        }
    }
}
