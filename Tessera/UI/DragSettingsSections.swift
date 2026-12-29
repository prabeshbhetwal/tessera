import SwiftUI
import TesseraCore

/// Ring › Drag to snap.
struct DragSnapSection: View {
    @Bindable var model: SettingsModel
    private var system: SystemTiling { SystemTilingWatch.shared.value }

    var body: some View {
        let snap = model.settings.dragSnap
        Section {
            Toggle("Snap windows dragged to a screen edge", isOn: $model.settings.dragSnap.enabled)
                .settingAnchor("Snap windows dragged to a screen edge")
            Group {
                Toggle("Left and right edges", isOn: $model.settings.dragSnap.sides)
                    .settingAnchor("Left and right edges")
                Toggle("Corners", isOn: $model.settings.dragSnap.corners)
                    .settingAnchor("Corners")
                Toggle("Top edge", isOn: $model.settings.dragSnap.top)
                    .settingAnchor("Top edge")
                SliderRow(title: "Pause at shared edges", value: $model.settings.dragSnap.sharedEdgePause,
                          range: DragSnapSettings.pauseRange, step: 0.1, format: { String(format: "%.1f s", $0) })
            }
            .disabled(!snap.enabled)
        } header: {
            InfoHeader("Drag to snap", info: "Drag a window until the pointer reaches an edge, then let go. The sides give halves, corners give quarters and the top fills the display. "
                + "Where two displays meet, the pointer has to rest there first.")
        } footer: {
            if snap.enabled, let conflict = Self.conflict(snap, system) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Label { Footer(conflict) } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                    }
                    Button("Open Desktop & Dock…") { Self.openDesktopSettings() }.controlSize(.small)
                }
            }
        }
        .task { await SystemTilingWatch.shared.refresh() }
        // Back from System Settings, perhaps with macOS tiling changed.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            Task { await SystemTilingWatch.shared.refresh() }
        }
    }

    /// What macOS keeps for itself of the places the person chose, and where to change that.
    static func conflict(_ snap: DragSnapSettings, _ system: SystemTiling) -> String? {
        let sides = system.sides && (snap.sides || snap.corners), top = system.top && (snap.top || snap.corners)
        let place: String, option: String
        switch (sides, top) {
        case (true, true):
            (place, option) = ("the edges and corners", "“Drag windows to left or right edge of screen to tile” and “Drag windows to menu bar to fill screen”")
        case (true, false): (place, option) = ("the side edges and corners", "“Drag windows to left or right edge of screen to tile”")
        case (false, true): (place, option) = ("the top edge", "“Drag windows to menu bar to fill screen”")
        case (false, false): return nil
        }
        return "macOS already tiles windows dragged to \(place), so Tessera leaves them to macOS. To use Tessera there, turn off \(option) in System Settings."
    }

    private static func openDesktopSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }
}

/// Live Preview for Drag to snap: the pointer at the edge being set, and where the window would go.
struct DragSnapSample: View {
    let settings: TesseraSettings
    let anchor: String
    private var system: SystemTiling { SystemTilingWatch.shared.value }

    private var action: WindowAction {
        switch anchor {
        case "Corners": .topLeftQuarter
        case "Top edge": .maximize
        default: .leftHalf
        }
    }

    /// Clear of the preview's label.
    private var pointer: UnitPoint {
        switch action {
        case .topLeftQuarter: .topLeading
        case .maximize: UnitPoint(x: 0.65, y: 0)
        default: UnitPoint(x: 0, y: 0.76)
        }
    }

    var body: some View {
        OverlaySample(theme: settings.activeTheme, action: action)
            .overlay {
                GeometryReader { proxy in
                    Image(systemName: "cursorarrow").font(.title3).foregroundStyle(.white)
                        .shadow(color: .black, radius: 1).padding(2).accessibilityHidden(true)
                        .offset(x: proxy.size.width * pointer.x, y: proxy.size.height * pointer.y)
                }
            }
            .opacity(isOn ? 1 : 0.45)
    }

    private var isOn: Bool { Self.isOn(anchor, settings.dragSnap) }

    static func isOn(_ anchor: String, _ snap: DragSnapSettings) -> Bool {
        switch anchor {
        case "Left and right edges": snap.enabled && snap.sides
        case "Corners": snap.enabled && snap.corners
        case "Top edge": snap.enabled && snap.top
        default: snap.enabled
        }
    }

    static func description(_ anchor: String, _ snap: DragSnapSettings, _ system: SystemTiling = .off) -> String {
        // macOS tiles by itself whatever is chosen here, so nothing may promise that a window stays put.
        let kept: String? = switch anchor {
        case "Left and right edges": system.sides ? "the left and right edges" : nil
        case "Corners": system.sides ? "the corners" : system.top ? "the top edge, corners included" : nil
        case "Top edge": system.top ? "the top edge" : nil
        case "Pause at shared edges": nil
        default: system.sides && system.top ? "the edges and corners" : system.sides ? "the side edges and corners" : system.top ? "the top edge" : nil
        }
        if let kept {
            return "macOS already tiles windows dragged to \(kept), whatever you choose here, and Esc cancels only Tessera’s part. "
                + "To use Tessera there, turn that off in System Settings › Desktop & Dock."
        }
        guard snap.enabled else { return "Off. Tessera leaves windows dragged to an edge where you let go." }
        let on = isOn(anchor, snap)
        switch anchor {
        case "Left and right edges":
            return on ? "Let go at the left or right edge and the window takes that half." : "Letting go at the left or right edge leaves the window there."
        case "Corners":
            return on ? "Let go in a corner and the window takes that quarter." : snap.sides
                ? "Corners count as part of the left and right edges." : "Letting go in a corner leaves the window there."
        case "Top edge":
            return on ? "Let go at the top edge and the window fills the display." : "Letting go at the top edge leaves the window there."
        case "Pause at shared edges":
            return "Where two displays meet, the pointer has to rest at the edge for \(String(format: "%.1f", snap.sharedEdgePause)) seconds before the window can snap."
        default: return "The preview appears once the pointer reaches an edge. Let go to snap, or move away to cancel."
        }
    }
}
