import SwiftUI
import TesseraCore

/// A miniature desktop using the same layout geometry and preview decisions as the live overlay.
struct OverlaySample: View {
    let theme: Theme
    let action: WindowAction

    var body: some View {
        desktop.aspectRatio(1512.0 / 949, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example desktop, \(action.displayName)")
    }

    private var desktop: some View {
        GeometryReader { proxy in
            let display = Self.display
            let current = CGRect(x: 80, y: 100, width: 640, height: 460)
            let goal = GridGeometry.frame(for: action, display: display, current: current)
            // Keep a neighbouring window under every layout so toggling dimming always has a visible example.
            let nearby = CGRect(x: goal.midX < display.frame.midX ? 16 : 760, y: 30, width: 735, height: 870)
            let style = theme.preview
            let example = PreviewModel.layers(
                PreviewInput(target: goal, current: current, neighbours: [nearby],
                             neighbourGoals: SnapSurroundings(current: current, nearby: [nearby], on: display)
                                .neighbourGoals(for: goal, displays: [display]),
                             selection: .wedge(index: 2, action: action), reduceMotion: true),
                settings: style)
            let sx = proxy.size.width / display.frame.width
            let sy = proxy.size.height / display.frame.height
            let scale = min(sx, sy)
            let target = scaled(goal, sx: sx, sy: sy)
            let neighbour = scaled(nearby, sx: sx, sy: sy)
            let colour = Color(hex: theme.previewHex)
            ZStack(alignment: .topLeading) {
                Rectangle().fill(LinearGradient(colors: [Color(nsColor: .windowBackgroundColor),
                    Color(nsColor: .underPageBackgroundColor)], startPoint: .topLeading, endPoint: .bottomTrailing))
                RoundedRectangle(cornerRadius: 5)
                    .fill(.quaternary)
                    .overlay {
                        if !example.dimRects.isEmpty {
                            RoundedRectangle(cornerRadius: 5).fill(Color(hex: theme.dimHex).opacity(style.dimStrength))
                        }
                    }
                    .frame(width: neighbour.width, height: neighbour.height)
                    .position(x: neighbour.midX, y: neighbour.midY)
                let shape = RoundedRectangle(cornerRadius: (style.useWindowCornerRadius ? 10 : style.cornerRadius) * scale)
                ForEach(Array(example.neighbourGoals.enumerated()), id: \.offset) { _, goal in
                    let frame = scaled(goal, sx: sx, sy: sy)
                    shape.fill(colour.opacity(0.12))
                        .overlay {
                            shape.strokeBorder((HexColor.isLight(theme.previewHex) ? Color.black : .white).opacity(0.45), lineWidth: 2)
                        }
                        .overlay { shape.strokeBorder(colour, lineWidth: 1) }
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                }
                let source = scaled(current, sx: sx, sy: sy)
                MockWindow()
                    .opacity(0.65)
                    .frame(width: source.width, height: source.height)
                    .position(x: source.midX, y: source.midY)
                if let outline = example.fromOutline {
                    let frame = scaled(outline, sx: sx, sy: sy)
                    let shape = RoundedRectangle(cornerRadius: 10 * scale)
                    let halo = HexColor.isLight(theme.outlineHex) ? Color.black : Color.white
                    shape
                        .strokeBorder(halo.opacity(0.6), lineWidth: 3)
                        .overlay {
                            shape.strokeBorder(Color(hex: theme.outlineHex), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        }
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                }
                shape.fill(colour.opacity(style.opacity))
                    .overlay {
                        switch style.style {
                        case .snapshot:
                            MockWindow().aspectRatio(current.width / current.height, contentMode: .fit).clipShape(shape)
                        case .appIcon:
                            let side = min(96 * scale, min(target.width, target.height) / 3)
                            Image(nsImage: NSApp.applicationIconImage)
                                .resizable().scaledToFit()
                                .frame(width: side, height: side)
                                .offset(y: example.label != nil && style.labelPosition == .center ? -target.height * 0.29 : 0)
                        case .tint:
                            EmptyView()
                        }
                    }
                    .overlay { shape.strokeBorder(colour, lineWidth: style.borderWidth * scale) }
                    .overlay(alignment: style.labelPosition == .bottom ? .bottom : .center) {
                        if let label = example.label {
                            sampleLabel(label)
                        }
                    }
                    .frame(width: target.width, height: target.height)
                    .position(x: target.midX, y: target.midY)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator, lineWidth: 0.5) }
    }

    private func sampleLabel(_ label: String) -> some View {
        ViewThatFits(in: .horizontal) {
            Text(label)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Text(label.replacingOccurrences(of: " · ", with: "\n"))
                .lineLimit(2)
                .minimumScaleFactor(0.72)
                .multilineTextAlignment(.center)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(Color(hex: theme.labelTextHex))
        .padding(.horizontal, 4).padding(.vertical, 2)
        .background(Color(hex: theme.labelHex).opacity(0.82), in: Capsule())
        .padding(2)
    }

    private static let display = DisplayContext(
        id: DisplayID(vendor: 0, model: 0, serial: 0, uuid: nil),
        visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949),
        range: ColumnRange(minCols: 2, maxCols: 2, defaultCols: 2, maxRows: 2, isPortrait: false),
        profile: DisplayProfile(columns: 2))

    private func scaled(_ rect: CGRect, sx: CGFloat, sy: CGFloat) -> CGRect {
        CGRect(x: rect.minX * sx, y: (Self.display.frame.height - rect.maxY) * sy,
               width: rect.width * sx, height: rect.height * sy)
    }
}

extension RingSettings {
    var sampleAction: WindowAction { wedges.indices.contains(2) ? wedges[2] : .rightHalf }
}

/// Stand-in for a window snapshot in the sample: title bar with traffic lights over a body.
private struct MockWindow: View {
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0).frame(width: 6, height: 6) }
                Spacer()
            }
            .padding(.horizontal, 6)
            .frame(height: 14)
            .background(.quaternary)
            Rectangle().fill(.background)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)) }
    }
}
