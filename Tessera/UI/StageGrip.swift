import AppKit
import SwiftUI
import TesseraCore

extension RingSettings {
    /// The largest radius the ring can have: its outer edge (radius + thickness / 2) stays inside the point threshold,
    /// which saving requires while pointing is on.
    var radiusCap: Double {
        let limits = SettingsGeometryLimits.ringRadius
        return max(limits.lowerBound, min(limits.upperBound, flickDistance - thickness / 2))
    }
    /// The thickest the ring can be, for the same reason, and never more than twice its radius.
    var thicknessCap: Double {
        let limits = SettingsGeometryLimits.ringThickness
        return max(limits.lowerBound, min(limits.upperBound, radius * 2, (flickDistance - radius) * 2))
    }
}

/// Which ring size the stage's handle edits: the cued slider's.
enum RingHandle: Equatable {
    case radius, thickness
}

/// Changes the live settings from the stage: `apply { $0.ring.radius = 60 }`.
typealias SettingsApply = (_ change: (inout TesseraSettings) -> Void) -> Void

/// A grab handle on the stage: a white dot with an accent ring and a resize pointer. It reports how far it has been
/// dragged sideways (view points since the drag began); the caller turns that into a setting or a live picture.
/// Esc during the drag calls `cancel`, so the caller can put back what it started with, and the rest of the drag
/// is ignored. While dragging, the stage holds still instead of replaying. Hidden from VoiceOver and the keyboard:
/// the form is their way in.
struct StageGrip: View {
    var begin: () -> Void = {}
    let change: (CGFloat) -> Void
    let cancel: () -> Void
    var end: () -> Void = {}
    /// False for a grip that only moves part of a picture, so its drag never holds back saving settings.
    var editsSettings = true

    @Environment(DemoCueState.self) private var cues: DemoCueState?
    /// The grip edits live settings, so a drag is saved once, when it ends, like a slider's.
    @Environment(\.settingsAdjusting) private var adjusting
    @State private var drag = StageGripDrag()
    /// Resets when SwiftUI ends or cancels the gesture, including the cases that never call `onEnded`.
    @GestureState private var pressed = false

    var body: some View {
        Circle()
            .fill(.white)
            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2))
            .frame(width: 12, height: 12)
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            .scaleEffect(drag.isDragging ? 1.2 : 1)
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 0)
                .updating($pressed) { _, state, _ in state = true }
                .onChanged { drag.changed($0.translation.width, actions: actions) }
                .onEnded { _ in drag.ended() })
            .onChange(of: pressed) { _, now in if !now { drag.ended() } }
            // A grip taken away mid-drag never sees the drag end: clean up here so the Esc monitor and the
            // stage's hold don't outlive it.
            .onDisappear { drag.ended() }
            .accessibilityHidden(true)
    }

    private var actions: StageGripDrag.Actions {
        let cues = cues, adjusting = editsSettings ? adjusting : nil
        return .init(begin: begin, change: change, cancel: cancel, end: end, hold: { holding in
            cues?.editing = holding
            adjusting?.isAdjusting = holding
        })
    }
}

/// The ring's resize handle: a grip on the ring's outer edge that sets the cued size within the slider's limits.
/// The outer edge moves one for one with the radius and by half any change in thickness.
struct StageRingHandle: View {
    let handle: RingHandle
    let ring: RingSettings
    let apply: SettingsApply
    @State private var start: RingSettings?

    var body: some View {
        StageGrip(begin: { start = ring }, change: { dx in
            guard var sized = start else { return }
            let points = dx / MockDesktop.ringScale
            switch handle {
            case .radius:
                sized.radius = min(max((sized.radius + points).rounded(), SettingsGeometryLimits.ringRadius.lowerBound), sized.radiusCap)
            case .thickness:
                sized.thickness = min(max((sized.thickness + points * 2).rounded(), SettingsGeometryLimits.ringThickness.lowerBound), sized.thicknessCap)
            }
            apply { $0.ring = sized }
        }, cancel: {
            if let start { apply { $0.ring = start } }
        }, end: { start = nil })
    }
}
