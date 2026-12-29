import AppKit
import SwiftUI
import TesseraCore

/// The assigned shortcut is a label in the example. Preview presses never send keyboard events.
enum CycleShortcutStatus: Equatable {
    case assigned(Hotkey), paused(Hotkey), disabled(Hotkey), intercepted(Hotkey), unassigned

    static func resolve(for cycle: Cycle, in settings: TesseraSettings) -> Self {
        selection(for: cycle.name, in: settings).status
    }

    static func selection(for name: String, in settings: TesseraSettings) -> (binding: HotkeyBinding?, status: Self) {
        selection(for: .cycle(name: name), in: settings)
    }

    static func selection(for command: Command, in settings: TesseraSettings) -> (binding: HotkeyBinding?, status: Self) {
        let bindings = settings.hotkeys.filter { $0.command == command }
        let recorded = bindings.filter { !$0.hotkey.isNone }
        guard let first = recorded.first else { return (bindings.first, .unassigned) }
        let table = HotkeyTable(settings.usableHotkeys)
        if let binding = recorded.first(where: { binding in
            binding.enabled && table.match(keyCode: binding.hotkey.keyCode, modifiers: binding.hotkey.modifiers) == command
        }) {
            return (binding, settings.hotkeysEnabled ? .assigned(binding.hotkey) : .paused(binding.hotkey))
        }
        if let binding = recorded.first(where: \.enabled) { return (binding, .intercepted(binding.hotkey)) }
        return (first, .disabled(first.hotkey))
    }

    var description: String {
        switch self {
        case .assigned(let key): return "Shortcut · \(key.displayString)"
        case .paused(let key): return "\(key.displayString) · Global shortcuts paused"
        case .disabled(let key): return "\(key.displayString) · Disabled"
        case .intercepted(let key): return "Another action uses \(key.displayString)"
        case .unassigned: return "No shortcut assigned"
        }
    }
}

/// The sample uses the real step tracker and geometry. Its clock lets a person take their time with each example.
struct CyclePreviewState {
    private var tracker = CycleTracker()
    private var presses = 0
    private(set) var frame: CGRect
    private(set) var stepIndex: Int?

    init(display: DisplayContext) { frame = DemoDisplay.loose(on: display) }

    mutating func advance(through cycle: Cycle, on display: DisplayContext) -> Bool {
        let now = Date(timeIntervalSinceReferenceDate: Double(presses))
        presses += 1
        for _ in cycle.steps.indices {
            let next = tracker.step(cycle: cycle.name, windowKey: "settings example", stepCount: cycle.steps.count, now: now)
            let goal = TargetResolver.frame(for: cycle.steps[next], display: display, current: frame)
            let difference = max(abs(goal.minX - frame.minX), abs(goal.maxX - frame.maxX),
                                 abs(goal.minY - frame.minY), abs(goal.maxY - frame.maxY))
            if difference <= 1 { continue }
            frame = goal
            stepIndex = next
            return true
        }
        return false
    }
}

/// A small, user-paced example shared by the live drawer and the larger preview sheet.
struct CyclesDemo: View {
    let settings: TesseraSettings
    var selectedName: String? = nil
    var displays: [DisplayContext] = []
    var artworkHeight: CGFloat = 68
    @Environment(DemoCueState.self) private var cues: DemoCueState?
    @State private var playback: CyclePreviewState?
    @State private var alreadyFits = false

    private struct Plan: Equatable {
        let cycle: Cycle
        let display: DisplayContext
        let displayDescription: String
    }

    private var plan: Plan? {
        let cued: String? = if case .cycle(let name) = cues?.cue { name } else { nil }
        let name = selectedName ?? cued
        guard let cycle = settings.cycles.first(where: { $0.name == name }) ?? settings.cycles.first else { return nil }
        let display: DisplayContext?
        switch cycle.display {
        case .current: display = displays.first
        case .cursor, .id, .index:
            display = DisplayResolver.resolve(cycle.display, displays: displays, windowFrame: nil, cursor: NSEvent.mouseLocation)
        }
        let description: String
        switch cycle.display {
        case .current: description = display == nil ? "Sample display" : "Window’s display"
        case .cursor: description = display.map { "Under the pointer · \(SettingsEffect.displayName($0))" }
            ?? "Sample display"
        case .id, .index: description = display.map(SettingsEffect.displayName) ?? "Selected display unavailable · Sample display"
        }
        return Plan(cycle: cycle, display: display ?? sampleDisplay, displayDescription: description)
    }

    var body: some View {
        Group {
            if let plan { example(plan) }
            else { Caption("Add a cycle to preview a sequence of layouts here.") }
        }
        .onChange(of: plan) { _, _ in
            playback = nil
            alreadyFits = false
        }
    }

    private func example(_ plan: Plan) -> some View {
        let cycle = plan.cycle
        let shortcut = CycleShortcutStatus.resolve(for: cycle, in: settings)
        let index = playback?.stepIndex.flatMap { cycle.steps.indices.contains($0) ? $0 : nil }
        return SettingsEffectCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(cycle.name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if !cycle.steps.isEmpty {
                        Button("Next Layout") { advance(plan) }
                            .controlSize(.small)
                            .accessibilityLabel("Advance sample for \(cycle.name)")
                            .accessibilityIdentifier("cycle-preview-advance")
                            .help("Only moves the sample window")
                    }
                }
                Text(shortcut.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("cycle-preview-shortcut-status")
                if cycle.steps.isEmpty {
                    Caption("Add a step to try this cycle.")
                } else {
                    SettingsEffectLayout(screen: plan.display.visibleFrame,
                                         windows: [playback?.frame ?? DemoDisplay.loose(on: plan.display)])
                        .frame(height: artworkHeight)
                        .accessibilityHidden(true)
                    let caption = index.map { "Step \($0 + 1) of \(cycle.steps.count) · \(cycle.steps[$0].previewSummary)" }
                        ?? "Ready · \(cycle.steps.count) \(cycle.steps.count == 1 ? "step" : "steps")"
                    Text(caption)
                        .font(.caption.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("cycle-preview-step")
                    if cycle.steps.count > 1 { sequence(count: cycle.steps.count, active: index) }
                    if alreadyFits { Caption("The sample window already fits every step.") }
                    Caption(plan.displayDescription)
                }
            }
        }
    }

    private func sequence(count: Int, active: Int?) -> some View {
        let start = min(max((active ?? 0) - 2, 0), max(count - 5, 0))
        return HStack(spacing: 5) {
            if start > 0 { Text("…").foregroundStyle(.secondary) }
            ForEach(start..<min(start + 5, count), id: \.self) { index in
                Text("\(index + 1)")
                    .monospacedDigit()
                    .foregroundStyle(active == index ? Color.accentColor : Color.secondary)
                    .frame(minWidth: 15)
                    .padding(3)
                    .background(active == index ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.10), in: Capsule())
            }
            if start + 5 < count { Text("…").foregroundStyle(.secondary) }
            Image(systemName: "repeat").foregroundStyle(.secondary)
        }
        .font(.caption2.weight(.semibold))
        .accessibilityHidden(true)
    }

    private func advance(_ plan: Plan) {
        var next = playback ?? CyclePreviewState(display: plan.display)
        let moved = next.advance(through: plan.cycle, on: plan.display)
        playback = next
        alreadyFits = !moved
        let message: String? = moved ? next.stepIndex.map { "Step \($0 + 1) of \(plan.cycle.steps.count), \(plan.cycle.steps[$0].previewSummary)" }
            : "The sample window already fits every step."
        if let message { AccessibilityNotification.Announcement(message).post() }
    }

    private var sampleDisplay: DisplayContext {
        let sample = DemoDisplay.context(CGSize(width: 1800, height: 1100), settings: settings)
        let range = ColumnRange(minCols: 3, maxCols: 3, defaultCols: 3, maxRows: 2, isPortrait: false)
        return DisplayContext(id: sample.id, frame: sample.frame, visibleFrame: sample.visibleFrame, range: range,
                              profile: DisplayProfile(columns: 3, gap: sample.profile.gap, padding: sample.profile.padding))
    }
}
