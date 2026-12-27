import AppKit
import QuartzCore
import SwiftUI
import TesseraCore

/// The same examples are shown beside the form and in the expanded Motion sheet.
struct MotionDemo: View {
    let settings: TesseraSettings
    var entry: SettingsEntry? = nil
    var direction = 2
    var compact = false
    var artworkHeight: CGFloat? = nil
    var playbackEnabled = true
    var replay = 0
    var reduceMotionOverride: Bool? = nil
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    private var reduceMotion: Bool { reduceMotionOverride ?? systemReduceMotion }
    private var motion: Example {
        switch entry?.section {
        case "Snap speed": .snap
        case "Preview transition": .morph
        default: .ring
        }
    }

    private enum Example: Equatable { case ring, snap, morph }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(entry?.title ?? "Ring selection")
                .font(.system(.title3, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            switch motion {
            case .ring:
                ringMotion
                    .id(reduceMotion)
            case .snap, .morph:
                MotionWindowSample(showsDestination: motion == .morph, seconds: duration, theme: settings.activeTheme,
                                   playbackEnabled: playbackEnabled, replay: replay, reduceMotion: reduceMotion)
                    .frame(height: artworkHeight ?? (compact ? 96 : 148))
                    .id(reduceMotion)
            }
            Text(explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        // Keyed by the kind of example, so moving between rows that show the same sample (Speed and Duration,
        // the morph switch and its speed) updates it in place instead of remounting and restarting it.
        .id(motion)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var ringMotion: some View {
        let sample = VisualSettingExamples.ring(for: entry, pane: .motion, settings: settings)
        return VStack(alignment: .leading, spacing: 6) {
            if !sample.notes.isEmpty {
                Text(sample.notes.joined(separator: " "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Group {
                if reduceMotion {
                    HStack(alignment: .top, spacing: 8) {
                        ringStill("Before", sample: sample, index: direction)
                        ringStill("After", sample: sample, index: (direction + 2) % RingMotion.count)
                    }
                } else {
                    ringExample(sample, index: direction)
                }
            }
            .frame(height: artworkHeight ?? (compact ? 96 : 190))
        }
    }

    private func ringStill(_ title: String, sample: VisualSettingExamples.RingExample, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.semibold))
            ringExample(sample, index: index)
        }
        .frame(maxWidth: .infinity)
    }

    private func ringExample(_ sample: VisualSettingExamples.RingExample, index: Int) -> some View {
        SettingsRingPreview(ring: sample.ring, theme: sample.theme, actionIndex: index,
                            showsMotionDemo: false, keyboardNavigation: settings.ringKeyNavigation,
                            automaticallyDemonstratesMotion: true, playbackEnabled: playbackEnabled,
                            replayRequest: replay, reduceMotionOverride: reduceMotion)
    }

    private var duration: Double {
        if motion == .snap { return settings.snapSeconds }
        let preview = settings.preview
        return preview.morph && preview.springResponse.isFinite
            ? min(max(preview.springResponse, 0), SettingsGeometryLimits.maxSpringResponse) : 0
    }

    private var explanation: String {
        if entry?.anchor == "Restore Defaults" {
            return "Restores Ring animation, snap speed, preview transitions, messages, tips and spoken feedback. Your tip history is kept."
        }
        switch motion {
        case .ring:
            if reduceMotion { return "With Reduce Motion on, the marker switches immediately when you select a direction." }
            return settings.ring.selectionMotionEnabled
                ? "While choosing a direction, the marker travels and nearby layout icons lift."
                : "The marker switches directly to the next direction. The layout icons stay still."
        case .snap:
            if reduceMotion { return "With Reduce Motion on, the window jumps to its destination after you snap it." }
            return duration > 0
                ? "After you snap, the window glides into place in \(formattedDuration)."
                : "After you snap, the window jumps to its destination immediately."
        case .morph:
            if reduceMotion { return "With Reduce Motion on, the destination jumps between selections. The sample window stays in place." }
            if duration > 0 {
                return "While you choose a layout, the destination glides smoothly in \(formattedDuration). The sample window stays in place."
            }
            let status = settings.preview.morph ? "The duration is zero, so transitions are instant." : "Preview animation is off."
            return "\(status) The destination jumps between selections while the sample window stays in place."
        }
    }

    private var formattedDuration: String { "\(duration.formatted(.number.precision(.fractionLength(0...2)))) s" }
}

/// A snap moves the sample window. A morph moves only the translucent destination over it.
private struct MotionWindowSample: View {
    let showsDestination: Bool
    let seconds: Double
    let theme: Theme
    let playbackEnabled: Bool
    let replay: Int
    let reduceMotion: Bool
    @State private var showsRight = false
    /// Bumped as each replay starts, so the sample jumps back to the left instead of springing there.
    @State private var jumps = 0

    var body: some View {
        Group {
            if reduceMotion {
                // A still comparison conveys the movement while respecting the system preference.
                HStack(alignment: .top, spacing: 8) {
                    stillFrame("Before", rightSelected: false)
                    stillFrame("After", rightSelected: true)
                }
            } else {
                scene(rightSelected: showsRight, response: seconds)
            }
        }
        .accessibilityHidden(true)
        .task(id: Playback(seconds: seconds, enabled: playbackEnabled && !reduceMotion, replay: replay)) {
            guard playbackEnabled, !reduceMotion else { return }
            jumps += 1
            setSide(false)
            let motionTime = showsDestination && seconds > 0
                ? CASpringAnimation(perceptualDuration: seconds, bounce: 0).settlingDuration : seconds
            let dwell = 0.9 + (motionTime.isFinite ? min(max(motionTime, 0), 2) : 0)
            do {
                for (step, right) in [true, false, true].enumerated() {
                    try await Task.sleep(for: step == 0 ? .milliseconds(240) : .seconds(dwell))
                    try Task.checkCancellation()
                    if !showsDestination, seconds > 0 {
                        // WindowService glides with cubic ease-out.
                        withAnimation(.timingCurve(1.0 / 3, 1, 2.0 / 3, 1, duration: seconds)) { showsRight = right }
                    } else {
                        setSide(right)
                    }
                }
            } catch { return }
        }
    }

    private func stillFrame(_ label: String, rightSelected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption.weight(.semibold))
            scene(rightSelected: rightSelected, response: 0)
        }
        .frame(maxWidth: .infinity)
    }

    private func scene(rightSelected: Bool, response: Double) -> some View {
        GeometryReader { geometry in
            let size = geometry.size
            let left = MotionWindowLayout.slot(in: size, right: false)
            let right = MotionWindowLayout.slot(in: size, right: true)
            let destination = rightSelected ? right : left
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                ForEach([false, true], id: \.self) { rightSide in
                    let slot = rightSide ? right : left
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .frame(width: slot.width, height: slot.height)
                        .position(x: slot.midX, y: slot.midY)
                }
                if showsDestination {
                    let window = MotionWindowLayout.window(in: size)
                    sampleWindow(in: window)
                    DestinationMotionLayer(theme: theme, right: rightSelected, response: response, jump: jumps)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    sampleWindow(in: destination)
                }
            }
        }
        .clipShape(.rect(cornerRadius: 12))
        .settingsSampleSurface()
    }

    private func setSide(_ right: Bool) {
        var instant = Transaction(animation: nil)
        instant.disablesAnimations = true
        withTransaction(instant) { showsRight = right }
    }

    private func sampleWindow(in frame: CGRect) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0).frame(width: 5, height: 5) }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(height: 14)
            .background(.quaternary)
            Rectangle().fill(.background)
        }
        .frame(width: frame.width, height: frame.height)
        .clipShape(.rect(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
        .shadow(color: .black.opacity(0.17), radius: 3, y: 1)
        .position(x: frame.midX, y: frame.midY)
    }

    private struct Playback: Equatable {
        let seconds: Double
        let enabled: Bool
        let replay: Int
    }
}
