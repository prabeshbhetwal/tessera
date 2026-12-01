import SwiftUI
import TesseraCore

/// A landscape grid and its destination. Switching off the guides leaves the destination visible.
struct RingGridSample: View {
    let ring: RingSettings
    let theme: Theme
    let span: ColumnSpan
    let columns: Int
    let activationBand: Band?

    var body: some View {
        Canvas { context, size in
            let frame = CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 5)
            guard frame.width > 0, frame.height > 0 else { return }
            let width = frame.width / CGFloat(columns)
            let guide = Color(hex: theme.ring.gridHex).opacity(0.55)
            let halo = (HexColor.isLight(theme.ring.gridHex) ? Color.black : Color.white).opacity(0.30)
            let preview = Color(hex: theme.previewHex)
            if let activation = activationRect(in: frame) {
                context.fill(Path(activation), with: .color(.accentColor.opacity(0.22)))
                if activation.height >= 16 {
                    let label = Text("Pointing zone").font(.caption2.weight(.semibold)).foregroundColor(.primary)
                    context.draw(label, at: CGPoint(x: activation.minX + 6, y: activation.midY), anchor: .leading)
                }
            }
            let spanRect = CGRect(
                x: frame.minX + CGFloat(span.columns.lowerBound) * width,
                y: span.band == .bottom ? frame.midY : frame.minY,
                width: CGFloat(span.columns.count) * width,
                height: span.band == .full ? frame.height : frame.height / 2
            )
            let destination = Path(roundedRect: spanRect.insetBy(dx: 1, dy: 1), cornerRadius: 3)
            context.fill(destination, with: .color(preview.opacity(theme.preview.opacity)))
            if theme.preview.borderWidth > 0 {
                context.stroke(destination, with: .color(preview), lineWidth: max(1, theme.preview.borderWidth * 0.6))
            }
            if ring.showGrid {
                for index in 0..<columns {
                    let column = CGRect(x: frame.minX + CGFloat(index) * width, y: frame.minY, width: width, height: frame.height)
                    context.stroke(Path(column), with: .color(halo), lineWidth: 3)
                    context.stroke(Path(column), with: .color(guide), lineWidth: 1)
                    if ring.showColumnNumbers {
                        let number = Text("\(index + 1)").font(.system(size: 10, weight: .semibold))
                            .foregroundColor(span.columns.contains(index) ? preview : .secondary)
                        context.draw(number, at: CGPoint(x: column.midX, y: column.minY + 10))
                    }
                }
                for fraction in [ring.topBand, 1 - ring.bottomBand] where fraction > 0 && fraction < 1 {
                    let y = frame.minY + frame.height * fraction
                    var guidePath = Path()
                    guidePath.move(to: CGPoint(x: frame.minX, y: y))
                    guidePath.addLine(to: CGPoint(x: frame.maxX, y: y))
                    context.stroke(guidePath, with: .color(halo), style: StrokeStyle(lineWidth: 3, dash: [3, 4]))
                    context.stroke(guidePath, with: .color(guide), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func activationRect(in frame: CGRect) -> CGRect? {
        switch activationBand {
        case .top where ring.topBand > 0:
            return CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height * ring.topBand)
        case .bottom where ring.bottomBand > 0:
            let height = frame.height * ring.bottomBand
            return CGRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height)
        default:
            return nil
        }
    }
}
