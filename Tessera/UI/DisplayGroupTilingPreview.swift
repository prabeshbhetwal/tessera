import SwiftUI
import TesseraCore

/// Illustrates a feasible subset when the requested group exceeds the display's capacity.
struct DisplayGroupTilingSample {
    let capacity: Int
    let plan: GroupTilingPlan?
    let overflow: Int

    init(display: DisplayContext, windowCount: Int) {
        capacity = GroupTiling.capacity(on: display)
        let requested = min(9, max(2, windowCount))
        let count = min(requested, capacity)
        let visible = display.visibleFrame
        let looseFrames = (0..<count).map { index in
            CGRect(x: visible.minX + visible.width * (0.06 + CGFloat(index % 3) * 0.27),
                   y: visible.minY + visible.height * (0.62 - CGFloat(index / 3) * 0.26),
                   width: visible.width * 0.33, height: visible.height * 0.32)
        }
        plan = GroupTiling.plan(for: looseFrames, display: display)
        overflow = requested - (plan?.frames.count ?? 0)
    }
}

struct DisplayGroupTilingPreview: View {
    let display: DisplayContext
    let anchor: String
    @Binding var windowCount: Int

    var body: some View {
        let sample = DisplayGroupTilingSample(display: display, windowCount: windowCount)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Stepper(value: $windowCount, in: 2...9) {
                    Text("\(windowCount) sample windows").font(.caption.weight(.semibold))
                }
                .accessibilityLabel("Sample window count")
                .accessibilityValue("\(windowCount)")
                .accessibilityIdentifier("group-tiling-sample-count")
                Spacer(minLength: 5)
                Text("\(sample.capacity) fit")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Display capacity, \(sample.capacity) windows")
            }
            if sample.overflow > 0 {
                Label(sample.overflow == 1 ? "1 window exceeds capacity" : "\(sample.overflow) windows exceed capacity",
                      systemImage: "rectangle.dashed")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("group-tiling-overflow")
            }
            if let plan = sample.plan {
                SettingsEffectLayout(screen: display.visibleFrame, windows: plan.frames,
                                     labels: plan.frames.indices.map { "\($0 + 1)" })
                    .frame(height: 86)
                    .accessibilityHidden(true)
                let shape = "\(plan.columns) × \(plan.rows)"
                Text("\(shape) layout · \(SettingsEffect.displayName(display))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(plan.columns) columns, \(plan.rows) rows on \(SettingsEffect.displayName(display))")
            }
            if sample.overflow > 0 {
                Caption("Shows the largest group that fits.")
            } else if anchor == "Full-height tile side" {
                Caption("Applies when a two-row grid has a full-height column beside stacked windows.")
            } else if anchor == "Group tiling layout" {
                Caption("Shows Tile All Windows for a group without a saved split.")
            }
        }
        .padding(.vertical, 2)
    }
}
