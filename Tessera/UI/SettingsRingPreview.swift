import SwiftUI
import TesseraCore

/// A local example of the Ring. Interactions update the sample selection only.
struct SettingsRingPreview: View {
    let ring: RingSettings
    let theme: Theme
    let actionIndex: Int
    let showsMotionDemo: Bool
    var initialSpan: ColumnSpan? = nil
    var activationBand: Band? = nil
    var keyboardSelection = false
    var keyboardNavigation = true
    var automaticallyDemonstratesMotion = false
    var playbackEnabled = true
    var reduceMotionOverride: Bool? = nil

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var chosenIndex: Int?
    @State private var showsGrid = false
    @State private var replay: Task<Void, Never>?

    private static let columns = 4
    private static let display = DisplayID(vendor: 0, model: 0, serial: 0, uuid: nil)
    private var span: ColumnSpan { initialSpan ?? ColumnSpan(columns: 1...1, band: .full) }

    private var index: Int { min(max(chosenIndex ?? actionIndex, 0), max(ring.wedges.count - 1, 0)) }
    private var reduceMotion: Bool { reduceMotionOverride ?? systemReduceMotion }
    private var displayRing: RingSettings {
        var style = ring
        if reduceMotion { style.selectionMotionEnabled = false }
        return style
    }
    private var gridAvailable: Bool { ring.pointing || keyboardNavigation }
    private var showsSpan: Bool { !automaticallyDemonstratesMotion && gridAvailable && (showsGrid || (!ring.directions && ring.pointing)) }
    private var keyboardSpan: Bool { showsSpan && (keyboardSelection || !ring.pointing) }
    private var showsPointingHint: Bool {
        showsSpan && ring.pointing && ring.clickToSpan && ring.pointingHintDue
            && theme.preview.showLabel && (theme.preview.labelShowsSize || theme.preview.labelShowsSlot)
    }
    private var canReplay: Bool { ring.showRing && ring.directions && ring.selectionMotionEnabled && !reduceMotion }
    private var automaticPlayback: AutomaticPlayback {
        AutomaticPlayback(enabled: automaticallyDemonstratesMotion && playbackEnabled && ring.showRing && ring.directions && !reduceMotion,
                          animated: ring.selectionMotionEnabled, startingIndex: actionIndex)
    }
    private var selection: Selection {
        if showsSpan { return .span(display: Self.display, span: span) }
        if ring.directions, ring.wedges.indices.contains(index) { return .wedge(index: index, action: ring.wedges[index]) }
        return .none
    }
    private var feedback: RingFeedback {
        RingFeedback.make(selection: selection, ring: ring, keyboard: keyboardSpan, keyboardEnabled: keyboardNavigation,
                          tapToTile: selection == .none && ring.tapTilesWindows, cancelling: false)
    }

    var body: some View {
        GeometryReader { viewport in
            let compact = viewport.size.height < 165
            VStack(spacing: compact ? 2 : 6) {
                artwork
                if ring.showRing && ring.showActionLabels { caption(compact: compact).padding(.bottom, compact ? 3 : 8) }
            }
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topTrailing) {
                if !automaticallyDemonstratesMotion { controls.padding(6) }
            }
        }
        .frame(minHeight: 0, idealHeight: 196)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: .separatorColor).opacity(0.65)).allowsHitTesting(false) }
        .onChange(of: actionIndex) { _, _ in
            stopReplay()
            chosenIndex = nil
            showsGrid = initialSpan != nil
        }
        .onChange(of: initialSpan, initial: true) { _, span in
            stopReplay()
            showsGrid = span != nil
        }
        .onChange(of: canReplay) { _, enabled in if !enabled { stopReplay() } }
        .onChange(of: ring.showGrid) { _, _ in showGridExample() }
        .onChange(of: ring.showColumnNumbers) { _, _ in showGridExample() }
        .onChange(of: ring.showPointingHint) { _, _ in showGridExample() }
        .onChange(of: ring.clickToSpan) { _, _ in showGridExample() }
        .onChange(of: ring.topBand) { _, _ in showGridExample() }
        .onChange(of: ring.bottomBand) { _, _ in showGridExample() }
        .onDisappear { stopReplay() }
        .accessibilityHidden(automaticallyDemonstratesMotion)
        .task(id: automaticPlayback) {
            guard automaticPlayback.enabled else { return }
            chosenIndex = nil
            let starting = index
            do {
                for (step, offset) in [2, 4, 0].enumerated() {
                    try await Task.sleep(for: .milliseconds(step == 0 ? 240 : 1_200))
                    try Task.checkCancellation()
                    chosenIndex = (starting + offset) % RingMotion.count
                }
            } catch { return }
        }
    }

    private var artwork: some View {
        GeometryReader { canvas in
            ZStack {
                if showsSpan {
                    RingGridSample(ring: ring, theme: theme, span: span, columns: Self.columns,
                                   activationBand: activationBand)
                } else if !ring.showRing, case let .wedge(_, action) = selection {
                    OverlaySample(theme: theme, action: action).padding(8)
                }
                if ring.frosted && ring.showRing {
                    Rectangle().fill(.regularMaterial)
                        .mask(DialMaterialMask(ring: ring))
                        .opacity(showsSpan ? 0.35 : 1)
                }
                DirectionDial(ring: displayRing, theme: theme, active: index, focused: index, keyboardFocus: false,
                              previewSelection: selection, previewColumns: Self.columns)
                if showsPointingHint && !(ring.showRing && ring.showActionLabels) {
                    Text("Click to add columns")
                        .font(.caption2)
                        .padding(3)
                        .background(.regularMaterial, in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { point in
                guard !automaticallyDemonstratesMotion, ring.showRing, ring.directions,
                      let wedge = RingDiagram.wedge(at: point, size: canvas.size, ring: ring, includesBoundary: true) else { return }
                choose(wedge)
            }
        }
        .focusable(!automaticallyDemonstratesMotion && ring.showRing && ring.directions)
        .onKeyPress(.leftArrow) { step(-1) }
        .onKeyPress(.rightArrow) { step(1) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ring preview")
        .accessibilityValue(feedback.title)
        .accessibilityAdjustableAction { direction in
            guard !automaticallyDemonstratesMotion, ring.showRing, ring.directions else { return }
            switch direction {
            case .increment: choose((index + 1) % RingMotion.count)
            case .decrement: choose((index + RingMotion.count - 1) % RingMotion.count)
            @unknown default: break
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 4) {
            if gridAvailable && (ring.directions || !ring.pointing) {
                let title = showsSpan ? "Show directions" : ring.pointing ? "Show pointing" : "Show keyboard grid"
                Button(title, systemImage: showsSpan ? "circle.dotted" : "rectangle.split.3x1") {
                    stopReplay()
                    showsGrid.toggle()
                }
                .help(title)
            }
            if showsMotionDemo {
                Button("Replay Ring motion", systemImage: "arrow.clockwise", action: replayMotion)
                    .disabled(!canReplay)
                    .help("Replay Ring motion")
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .controlSize(.small)
    }

    private func caption(compact: Bool) -> some View {
        let colour = Color(cgColor: HexColor.cgColor(theme.labelTextHex))
        let hint = showsPointingHint ? "Click to add columns" : feedback.hint
        return VStack(spacing: compact ? 1 : 3) {
            Text(feedback.title).font(.system(size: compact ? 11 : 13, weight: .semibold))
            Text(hint).font(.system(size: compact ? 9 : 11)).foregroundStyle(colour.opacity(0.75))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .foregroundStyle(colour)
        .padding(.horizontal, 12)
        .padding(.vertical, compact ? 4 : 6)
        .background(Color(cgColor: HexColor.cgColor(theme.labelHex, alpha: 0.96)), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }

    private func choose(_ direction: Int) {
        stopReplay()
        showsGrid = false
        chosenIndex = direction
    }

    private func step(_ offset: Int) -> KeyPress.Result {
        guard !automaticallyDemonstratesMotion, ring.showRing, ring.directions else { return .ignored }
        choose((index + offset + RingMotion.count) % RingMotion.count)
        return .handled
    }

    private func showGridExample() {
        guard gridAvailable else { return }
        stopReplay()
        showsGrid = true
    }

    private func replayMotion() {
        guard canReplay else { return }
        stopReplay()
        let starting = index
        showsGrid = false
        replay = Task { @MainActor in
            for step in [1, 2, 3, 4, 0] {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                chosenIndex = (starting + step) % RingMotion.count
            }
            replay = nil
        }
    }

    private func stopReplay() {
        replay?.cancel()
        replay = nil
    }

    private struct AutomaticPlayback: Equatable {
        let enabled: Bool
        let animated: Bool
        let startingIndex: Int
    }
}

private struct DialMaterialMask: Shape {
    let ring: RingSettings

    func path(in rect: CGRect) -> Path {
        guard let layout = RingDiagram.layout(for: rect.size, ring: ring, includesBoundary: true) else { return Path() }
        let zoom = layout.zoom
        var transform = CGAffineTransform(a: zoom, b: 0, c: 0, d: -zoom,
                                          tx: rect.midX - layout.centre.x * zoom, ty: rect.midY + layout.centre.y * zoom)
        return RingGeometry.path(center: layout.centre, ring: ring).copy(using: &transform).map(Path.init) ?? Path()
    }
}
