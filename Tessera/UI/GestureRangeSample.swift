import SwiftUI
import TesseraCore

/// A fixed scale makes changes to a gesture threshold visible even when the dial is fitted to its panel.
struct GestureRangeSample: View {
    let ring: RingSettings
    let anchor: String

    private var isBand: Bool { anchor == "Top band" || anchor == "Bottom band" }

    var body: some View {
        if isBand {
            GeometryReader { area in
                let top = area.size.height * ring.topBand
                let bottom = area.size.height * ring.bottomBand
                VStack(spacing: 0) {
                    Color.accentColor.opacity(anchor == "Top band" ? 0.65 : 0.15).frame(height: top)
                    Color.secondary.opacity(0.09)
                    Color.accentColor.opacity(anchor == "Bottom band" ? 0.65 : 0.15).frame(height: bottom)
                }
            }
            .frame(height: 68)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel("Landscape pointing bands")
        } else {
            VStack(spacing: 4) {
                GeometryReader { area in
                    let scale = area.size.width / SettingsGeometryLimits.maxPointThreshold
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary).frame(height: 5)
                        Rectangle().fill(.tint.opacity(0.38))
                            .frame(width: (ring.outerRadius - ring.cancelRadius) * scale, height: 9)
                            .offset(x: ring.cancelRadius * scale)
                        Capsule().fill(.primary).frame(width: 2, height: 13).offset(x: ring.radius * scale - 1)
                        Circle().fill(.tint).frame(width: 9, height: 9)
                            .offset(x: min(max(0, ring.flickDistance * scale - 4.5), area.size.width - 9))
                    }
                    .frame(maxHeight: .infinity)
                }
                .frame(height: 18)
                HStack {
                    Text("Centre")
                    Spacer()
                    Text("400 pt")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Label("Ring band", systemImage: "rectangle.fill")
                    Label("Point threshold", systemImage: "circle.fill")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Direction radius \(Int(ring.radius)) points, pointing begins at \(Int(ring.flickDistance)) points")
        }
    }
}
