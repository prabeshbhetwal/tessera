import SwiftUI
import TesseraCore

/// Same saved row and swapped windows in every comparison. The wide gap makes its behaviour readable at drawer size.
enum SplitOrderSample {
    static let screen = CGRect(x: 0, y: 0, width: 160, height: 100)
    static let labels = ["A", "B"]
    static let current = [
        CGRect(x: 112, y: 10, width: 48, height: 80),
        CGRect(x: 0, y: 10, width: 72, height: 80),
    ]
    private static let remembered = LearnedSplit(key: SplitKey(display: "", bundleIDs: labels), slots: [
        Slot(bundleID: "A", rect: UnitRect(x: 0, y: 0.1, width: 0.30, height: 0.8)),
        Slot(bundleID: "B", rect: UnitRect(x: 0.55, y: 0.1, width: 0.45, height: 0.8)),
    ], updated: .distantPast)

    static func frames(restoresOrder: Bool, gapPlacement: SplitGapPlacement) -> [CGRect] {
        SplitApplier.frames(for: remembered, windows: zip(labels, current).map { (Optional($0), $1) },
                           usable: screen, portrait: false, restoresOrder: restoresOrder, gapPlacement: gapPlacement) ?? []
    }

    static func gap(in frames: [CGRect]) -> CGRect? {
        guard frames.count == 2 else { return nil }
        let sorted = frames.sorted { $0.minX < $1.minX }
        let edges = [(screen.minX, sorted[0].minX), (sorted[0].maxX, sorted[1].minX), (sorted[1].maxX, screen.maxX)]
        guard let gap = edges.max(by: { $0.1 - $0.0 < $1.1 - $1.0 }), gap.1 - gap.0 > 1 else { return nil }
        return CGRect(x: gap.0, y: 10, width: gap.1 - gap.0, height: 80)
    }
}

struct SplitOrderComparison: View {
    let settings: TesseraSettings
    let comparesGaps: Bool
    var diagramHeight: CGFloat = 60

    var body: some View {
        SettingsEffectCard {
            if comparesGaps { gapChoices }
            else { orderChoices }
        }
    }

    private var orderChoices: some View {
        let result = SplitOrderSample.frames(restoresOrder: settings.splitRestoresOrder, gapPlacement: settings.splitGapPlacement)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Saved order was A, then B.")
                .font(.callout)
            HStack(alignment: .top, spacing: 8) {
                column("Current order", detail: "B before A", frames: SplitOrderSample.current)
                column("After restoring", detail: settings.splitRestoresOrder ? "A before B" : "B before A", frames: result, selected: true)
            }
        }
    }

    private var gapChoices: some View {
        VStack(alignment: .leading, spacing: 8) {
            if settings.splitRestoresOrder {
                Label("Restore last order is on", systemImage: "info.circle")
                    .font(.callout.weight(.semibold))
                restoredStrip
                Divider()
                Text("If Restore last order is off")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 8) {
                    gapChoice(.staysInPlace, title: "Stays in place", detail: "B · gap · A")
                    gapChoice(.followsNeighbour, title: "Follows its neighbour", detail: "B · A · gap")
                }
            } else {
                Text("Saved order A, B → current order B, A")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                let stays = settings.splitGapPlacement == .staysInPlace
                HStack(alignment: .top, spacing: 8) {
                    column("Before restore", detail: "B before A", frames: SplitOrderSample.current)
                    gapChoice(settings.splitGapPlacement, title: stays ? "Stays in place" : "Follows its neighbour",
                              detail: stays ? "B · gap · A" : "B · A · gap")
                }
            }
        }
    }

    private var restoredStrip: some View {
        let frames = SplitOrderSample.frames(restoresOrder: true, gapPlacement: settings.splitGapPlacement)
        let strip = CGAffineTransform(scaleX: 1, y: 0.3)
        return SplitPreviewDiagram(screen: SplitOrderSample.screen.applying(strip),
                                   windows: frames.map { $0.applying(strip) },
                                   labels: SplitOrderSample.labels, emptySpace: SplitOrderSample.gap(in: frames)?.applying(strip))
            .frame(height: 36)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Restored layout: A, then a gap, then B")
    }

    private func gapChoice(_ placement: SplitGapPlacement, title: String, detail: String) -> some View {
        let frames = SplitOrderSample.frames(restoresOrder: false, gapPlacement: placement)
        return column(title, detail: detail, frames: frames, selected: settings.splitGapPlacement == placement)
    }

    private func column(_ title: String, detail: String, frames: [CGRect], selected: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold))
                .lineLimit(comparesGaps ? 2 : 1, reservesSpace: comparesGaps)
                .fixedSize(horizontal: false, vertical: true)
            SplitPreviewDiagram(screen: SplitOrderSample.screen, windows: frames, labels: SplitOrderSample.labels,
                                emptySpace: SplitOrderSample.gap(in: frames))
                .frame(height: comparesGaps && settings.splitRestoresOrder ? diagramHeight * 0.84 : diagramHeight)
            Text(detail).font(.caption).foregroundStyle(.secondary)
            if selected && comparesGaps {
                Text(settings.splitRestoresOrder ? "Saved choice" : "In use")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
        .background(selected ? Color.accentColor.opacity(0.10) : .clear, in: .rect(cornerRadius: 7))
        .accessibilityElement(children: .combine)
    }
}

/// AppKit-oriented desktop geometry with labelled window identities and a separately marked empty slot.
struct SplitPreviewDiagram: View {
    let screen: CGRect
    let windows: [CGRect]
    let labels: [String]
    var emptySpace: CGRect?
    var coveredWindow: CGRect?

    var body: some View {
        Canvas { context, size in
            guard screen.width > 0, screen.height > 0 else { return }
            let scale = min(size.width / screen.width, size.height / screen.height)
            let origin = CGPoint(x: (size.width - screen.width * scale) / 2, y: (size.height - screen.height * scale) / 2)
            func map(_ frame: CGRect) -> CGRect {
                CGRect(x: origin.x + (frame.minX - screen.minX) * scale, y: origin.y + (screen.maxY - frame.maxY) * scale,
                       width: frame.width * scale, height: frame.height * scale)
            }
            context.fill(Path(roundedRect: map(screen), cornerRadius: 4), with: .color(.secondary.opacity(0.15)))
            if let emptySpace {
                let gap = map(emptySpace).insetBy(dx: 1, dy: 1)
                let path = Path(roundedRect: gap, cornerRadius: 3)
                context.fill(path, with: .color(.orange.opacity(0.23)))
                context.stroke(path, with: .color(.orange), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                if gap.width >= 22, gap.height >= 14 {
                    context.draw(Text("Gap").font(.caption2.weight(.semibold)), at: CGPoint(x: gap.midX, y: gap.midY))
                }
            }
            for (index, window) in windows.enumerated() {
                let clipped = screen.intersection(window)
                guard !clipped.isEmpty, !clipped.isNull else { continue }
                let frame = map(clipped)
                let label = labels.indices.contains(index) ? labels[index] : ""
                let colour: Color = switch label {
                case "A": .teal
                case "B": .indigo
                case "C": .pink
                default: .accentColor
                }
                let tile = Path(roundedRect: frame, cornerRadius: min(4, frame.width / 3, frame.height / 3))
                context.fill(tile, with: .color(colour.opacity(0.44)))
                context.stroke(tile, with: .color(colour.opacity(0.9)), lineWidth: 1)
                if !label.isEmpty, frame.width > 14, frame.height > 14 {
                    context.draw(Text(label).font(.caption.weight(.bold)), at: CGPoint(x: frame.midX, y: frame.midY))
                }
            }
            if let coveredWindow {
                let outline = Path(roundedRect: map(coveredWindow), cornerRadius: 3)
                context.stroke(outline, with: .color(.indigo), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
            }
        }
        .accessibilityHidden(true)
    }
}
