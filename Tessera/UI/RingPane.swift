import SwiftUI
import TesseraCore

/// How the ring behaves: the trigger that opens it, gestures, what each direction does, and its size and zones. Drag to
/// snap, the other way to place a window by pointing, sits beside the gestures.
/// How it looks (whether it shows, icons, grid, colours) is in Appearance (`RingLookSections`).
struct RingPane: View {
    @Bindable var model: SettingsModel
    @Environment(\.settingsInspector) private var navigation
    @Environment(\.settingsHighlight) private var highlight
    @State private var focusedWedge = 0
    @State private var recordingChord = false
    @State private var zonesExpanded = false

    private static let zoneAnchors: Set<String> = [
        "Radius", "Thickness", "Point threshold", "Top band", "Bottom band",
    ]

    static let directions = ["Up", "Up-right", "Right", "Down-right", "Down", "Down-left", "Left", "Up-left"]

    static var ringKeys: [(key: String, effect: String)] {
        let keys = KeyNames.columnKeys
        let more = keys.more.first?.displayString ?? "Keypad +"
        let fewer = keys.fewer.first?.displayString ?? "Keypad −"
        return [
            ("← / →", "Move one column"),
            ("⇧← / ⇧→", "Extend the span"),
            ("↑ / ↓", "Bottom, full, top band"),
            ("1 – 9", "Jump to that column"),
            ("\(more) / \(fewer)", "One more or one fewer column"),
            ("⇥ / ⇧⇥", "Next or previous display"),
            ("↩", "Apply and close"),
            ("⎋", "Cancel"),
        ]
    }

    /// Include a saved band outside the slider's usual range and keep room for its opposite band.
    private func bandRange(_ current: Double, opposite: Double) -> ClosedRange<Double> {
        let limit = max(0, 0.9 - opposite)
        return min(0.1, current, limit)...max(current, limit)
    }

    var body: some View {
        let ring = $model.settings.ring
        let r = model.settings.ring
        let theme = model.settings.activeTheme
        Form {
            Section {
                ChordRecorder(chord: $model.settings.trigger, recording: $recordingChord)
                    .settingAnchor("Chord")
            } header: {
                InfoHeader("Trigger", info: "Hold these keys to open the Ring, then let go to snap. "
                    + "Click the keys to record new ones, or select them and press Delete for the default.")
            } footer: {
                if recordingChord {
                    Footer("Hold the keys you want, then let go. Esc cancels.")
                } else if model.settings.trigger.keyCodes.count == 1 {
                    Footer("A single-key trigger can open the Ring during other shortcuts.")
                }
            }

            Section {
                WedgePicker(ring: r, theme: theme, focused: $focusedWedge)
                    .frame(height: 200)
                    .settingAnchor("Directions")
                Picker(Self.directions[focusedWedge % Self.directions.count], selection: ring.wedges[focusedWedge]) {
                    ForEach(WindowAction.allCases, id: \.self) { action in
                        Text(action.displayName).tag(action)
                    }
                }
            } header: {
                InfoHeader("Directions", info: "Click a direction on the Ring, or use ← →, then choose what it does.")
            }
            .disabled(!r.directions)

            Section {
                Toggle("Directions: flick towards a layout", isOn: ring.directions).settingAnchor("Directions: flick towards a layout")
                Toggle("Pointing: slow down to pick a column", isOn: $model.pointing).settingAnchor("Pointing: slow down to pick a column")
                Toggle("Click while pointing to span several columns", isOn: ring.clickToSpan).settingAnchor("Click while pointing to span several columns")
                    .disabled(!r.pointing)
                Toggle("Scroll while holding to change the column count", isOn: ring.scrollChangesColumns).settingAnchor("Scroll while holding to change the column count")
                Toggle("Press and release without moving to tile all windows", isOn: ring.tapTilesWindows).settingAnchor("Press and release without moving to tile all windows")
            } header: {
                InfoHeader("Gestures", info: "Move past the icons and slow down or pause to point at a column. "
                    + "Return to the middle to clear the window selection. Press Esc or right-click to cancel.")
            } footer: {
                if r.tapTilesWindows && (r.directions || r.pointing) {
                    Footer("Pressing and letting go without moving tiles every window on that display.")
                } else if !r.directions && !r.pointing {
                    Footer(model.settings.ringKeyNavigation
                        ? "Mouse gestures are off. While holding the trigger, use the arrow keys and Return."
                        : "Gestures and ring keys are both off, so holding the trigger does nothing.")
                }
            }

            DragSnapSection(model: model)

            Section("Ring keyboard") {
                Toggle("Navigate the open Ring with the keyboard", isOn: $model.settings.ringKeyNavigation).settingAnchor("Navigate the open ring with the keyboard")
                DisclosureGroup("Keys while the Ring is open") {
                    ForEach(Self.ringKeys, id: \.key) { row in
                        LabeledContent(row.key, value: row.effect)
                    }
                }
                .disabled(!model.settings.ringKeyNavigation)
            }

            Section {
                DisclosureGroup("Size and gesture zones", isExpanded: $zonesExpanded) {
                    let pointMin = min(max(r.outerRadius, r.deadZone + 1).rounded(.up), SettingsGeometryLimits.maxPointThreshold)
                    let radii = SettingsGeometryLimits.ringRadius
                    let thicknesses = SettingsGeometryLimits.ringThickness
                    SliderRow(title: "Radius", value: ring.radius, range: radii.lowerBound...r.radiusCap)
                        .disabled(!r.showRing)
                    SliderRow(title: "Thickness", value: ring.thickness,
                              range: thicknesses.lowerBound...r.thicknessCap)
                        .disabled(!r.showRing)
                    if !r.showRing {
                        Caption("Turn on Show the Ring in Appearance to adjust its size.")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    SliderRow(title: "Point threshold", value: ring.flickDistance, range: pointMin...SettingsGeometryLimits.maxPointThreshold)
                        .disabled(!(r.directions && r.pointing))
                    SliderRow(title: "Top band", value: ring.topBand, range: bandRange(r.topBand, opposite: r.bottomBand), step: 0.05, format: SliderRow.percent)
                        .disabled(!r.pointing)
                    SliderRow(title: "Bottom band", value: ring.bottomBand, range: bandRange(r.bottomBand, opposite: r.topBand), step: 0.05, format: SliderRow.percent)
                        .disabled(!r.pointing)
                }
            } header: {
                InfoHeader("Size and gesture zones", info: "Return within \(SliderRow.points(r.cancelRadius)) of the centre to clear the window selection. "
                    + "Point threshold sets how far you must move before the grid can appear. "
                    + "While pointing, the top and bottom bands snap a window to half height.")
            }

            // The ring's look switches belong to Appearance, which resets them.
            ResetSection(keeps: "Keeps Ring appearance and selection animation.",
                         changes: "You’ll lose your trigger, the layouts you chose for the eight directions, and your gesture, drag to snap, keyboard and size choices.") {
                var next = model.settings
                next.ring = .default
                next.ring.takeLook(from: model.settings.ring)
                next.ring.selectionMotion = model.settings.ring.selectionMotion
                next.ringKeyNavigation = true
                next.trigger = .default
                next.dragSnap = DragSnapSettings()
                model.settings = next
            }
        }
        .formStyle(.grouped)
        .onChange(of: focusedWedge, initial: true) { _, direction in navigation?.ringIndex = direction }
        .onChange(of: highlight, initial: true) { _, id in
            if let id, Self.zoneAnchors.contains(where: { id == "ring/\($0)" }) { zonesExpanded = true }
        }
    }
}

/// Click a wedge to focus it. Hover previews a direction, and keyboard or VoiceOver navigation edits the focus.
private struct WedgePicker: View {
    let ring: RingSettings
    let theme: Theme
    @Binding var focused: Int
    @FocusState private var hasFocus: Bool
    @State private var hovered: Int?

    private var target: Int { hovered ?? focused }

    var body: some View {
        GeometryReader { geometry in
            DirectionDial(ring: ring, theme: theme, active: target, focused: focused, keyboardFocus: hasFocus)
                .background { DialMaterial(ring: ring, theme: theme) }
                .contentShape(.interaction, DialHitArea(ring: ring), eoFill: true)
                .onTapGesture { location in
                    guard let hit = RingDiagram.wedge(at: location, size: geometry.size, ring: ring) else { return }
                    hovered = nil
                    focused = hit
                    hasFocus = true
                }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): hovered = RingDiagram.wedge(at: point, size: geometry.size, ring: ring)
                    case .ended: hovered = nil
                    }
                }
        }
        .focusable()
        .focused($hasFocus)
        .onChange(of: hasFocus) { _, entered in if entered { hovered = nil } }
        .onKeyPress(.leftArrow) { stepFocus(-1); return .handled }
        .onKeyPress(.rightArrow) { stepFocus(1); return .handled }
        .accessibilityElement()
        .accessibilityLabel("Ring directions")
        .accessibilityValue("\(RingPane.directions[focused]): \(ring.wedges[focused].displayName)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: stepFocus(1)
            case .decrement: stepFocus(-1)
            @unknown default: break
            }
        }
    }

    private func stepFocus(_ step: Int) {
        hovered = nil
        let count = RingPane.directions.count
        focused = (focused + step + count) % count
    }
}

private struct DialHitArea: Shape {
    let ring: RingSettings

    func path(in rect: CGRect) -> Path {
        guard let layout = RingDiagram.layout(for: rect.size, ring: ring) else { return Path() }
        var path = Path()
        for radius in [layout.outerHitRadius, layout.innerHitRadius] {
            path.addEllipse(in: CGRect(x: rect.midX - radius, y: rect.midY - radius, width: 2 * radius, height: 2 * radius))
        }
        return path
    }
}

#Preview {
    RingPane(model: SettingsModel())
}
