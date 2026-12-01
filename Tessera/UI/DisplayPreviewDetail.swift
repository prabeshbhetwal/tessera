import SwiftUI
import TesseraCore

/// A close-up keeps point-sized gaps and padding visible on a wide-screen miniature.
struct DisplaySpacingDetail: View {
    let spacing: Double
    let showsGap: Bool
    let portrait: Bool

    var body: some View {
        SettingsEffectCard {
            VStack(alignment: .leading, spacing: 7) {
                Text(showsGap ? "Between windows" : "At the screen edge")
                    .font(.caption.weight(.semibold))
                GeometryReader { geometry in
                    drawing(in: geometry.size)
                }
                .frame(height: 66)
                Text("Close-up · \(SettingsEffect.number(spacing, unit: "pt"))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(showsGap ? "Gap between windows" : "Padding at the screen edge"), \(SettingsEffect.number(spacing, unit: "pt"))")
    }

    private func drawing(in size: CGSize) -> some View {
        let vertical = showsGap && portrait
        let length = vertical ? size.height : size.width
        let space = min(max(spacing, 0), max(length - 24, 0))
        let side = (length - space) / 2
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5).fill(.secondary.opacity(0.12))
            if vertical {
                VStack(spacing: 0) {
                    window.frame(height: side)
                    marker.frame(height: space)
                    window.frame(height: side)
                }
            } else if showsGap {
                HStack(spacing: 0) {
                    window.frame(width: side)
                    marker.frame(width: space)
                    window.frame(width: side)
                }
            } else {
                HStack(spacing: 0) {
                    Rectangle().fill(.secondary.opacity(0.55)).frame(width: 2)
                    marker.frame(width: space)
                    window.padding(.vertical, 5)
                        .padding(.trailing, 5)
                }
            }
        }
        .clipShape(.rect(cornerRadius: 5))
        .accessibilityHidden(true)
    }

    private var window: some View {
        Rectangle().fill(.tint.opacity(0.20))
            .overlay { Rectangle().strokeBorder(.tint.opacity(0.65)) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var marker: some View {
        Rectangle().fill(.orange.opacity(0.45))
    }
}

/// Show the sizing constraint itself. A display can keep the same grid across several slider values.
struct DisplaySizingDetail: View {
    let title: String
    let value: Double
    let scale: Double

    var body: some View {
        SettingsEffectCard {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(title).font(.caption.weight(.semibold))
                    Spacer()
                    Text(SettingsEffect.number(value, unit: "pt"))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                GeometryReader { geometry in
                    let length = geometry.size.width * min(max(value / scale, 0), 1)
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 4).fill(.secondary.opacity(0.12))
                        RoundedRectangle(cornerRadius: 4)
                            .fill(.tint.opacity(0.32))
                            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.tint.opacity(0.72)) }
                            .frame(width: length)
                    }
                }
                .frame(height: 20)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
