import AppKit
import SwiftUI
import TesseraCore

/// Looping flick on the person's own Ring, drawn by the production layers: a dot leaves the centre and the direction it
/// heads for lights up.
struct FlickDemo: View {
    let settings: TesseraSettings
    /// Ring directions to flick to in turn, clockwise from the top.
    var directions = [6, 2, 0, 3, 7]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// False while the onboarding window is hidden or covered, so the loop stops.
    @State private var windowVisible = true
    @State private var turn = 0
    @State private var flicked = true

    private var ring: RingSettings {
        var ring = settings.ring
        ring.showRing = true
        ring.directions = true
        ring.showBoundary = false
        return ring
    }

    private var wedge: Int { directions[turn % directions.count] }

    var body: some View {
        GeometryReader { area in
            let angle = Double(wedge) * .pi / 4
            // Short of the icons, so the dot never covers the one it heads for.
            let reach = flicked ? min(area.size.width, area.size.height) * 0.2 : 0
            DirectionDial(ring: ring, theme: settings.selectedTheme, active: wedge, focused: wedge, keyboardFocus: false,
                          previewSelection: flicked ? .wedge(index: wedge, action: ring.wedges[wedge]) : Selection.none)
                .overlay {
                    Circle().fill(.primary).frame(width: 10, height: 10)
                        .offset(x: sin(angle) * reach, y: -cos(angle) * reach)
                }
        }
        .background(WindowOcclusionReader(isVisible: $windowVisible))
        .task(id: windowVisible && !reduceMotion) {
            guard windowVisible, !reduceMotion else { flicked = true; return }
            while !Task.isCancelled {
                withAnimation(.easeOut(duration: 0.35)) { flicked = true }
                do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
                withAnimation(.easeOut(duration: 0.15)) { flicked = false }
                do { try await Task.sleep(for: .seconds(0.5)) } catch { return }
                turn += 1
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Animation: the pointer moves outward and the Ring highlights the direction it heads for.")
    }
}

/// Reports whether any part of the hosting window can be seen.
private struct WindowOcclusionReader: NSViewRepresentable {
    @Binding var isVisible: Bool

    func makeNSView(context: Context) -> ReaderView { ReaderView() }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onChange = { visible in if isVisible != visible { isVisible = visible } }
    }

    static func dismantleNSView(_ view: ReaderView, coordinator: ()) { view.stopObserving() }

    final class ReaderView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.report() } }
            report()
        }

        func stopObserving() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
        }

        private func report() {
            // Never during SwiftUI's own update pass. The state is read when the report lands, so an older
            // notification can't overwrite a newer one.
            Task { @MainActor [weak self] in
                guard let self, observer != nil else { return }
                onChange?(window?.occlusionState.contains(.visible) ?? false)
            }
        }
    }
}
