import AppKit
import TesseraCore

/// Where Swap and Drag to snap meet the Ring's overlay, commands and input.
extension Coordinator {
    func makeDragController() -> WindowDragController {
        WindowDragController(executor: executor, hooks: .init(
            isAllowed: { [weak self] in self?.allowsWindowDrags ?? false },
            draw: { [weak self] in self?.drawDrag($0, image: $1, displays: $2) },
            image: { [weak self] in await self?.previewImage(for: $0, while: $1) },
            run: { [weak self] command in
                // Not awaited: a glide must never hold up the next drag.
                Task { await self?.run(command, source: .hand) }
            },
            window: { [windows = executor.windows] in await windows.window(for: $0) }))
    }

    private func drawDrag(_ layers: PreviewLayers?, image: CGImage?, displays: [DisplayContext]) {
        // An open Ring has the overlay.
        guard !isRingOpen else { return }
        guard let layers else {
            if isShowingDrag { overlay.hide() }
            isShowingDrag = false
            return
        }
        let settings = model.settings, reduceMotion = OverlayAccessibility.shared.reduceMotion
        if !isShowingDrag {
            isShowingDrag = true
            stopSample()
            overlay.show(origin: .zero, displays: displays, ring: settings.ring, theme: settings.activeTheme, reduceMotion: reduceMotion,
                         showsRing: false)
        }
        overlay.update(selection: .wedge(index: 0, action: .center), layers: layers, image: image, displays: displays,
                       pointMode: false, cancelling: false, reduceMotion: reduceMotion)
    }

    private func previewImage(for window: WindowRef, while isWanted: @escaping @MainActor @Sendable () -> Bool) async -> CGImage? {
        switch model.settings.preview.style {
        case .tint: return nil
        case .appIcon: return appIcon(for: window.pid)
        case .snapshot:
            guard Permissions.isScreenCaptureAllowed, let id = window.windowID else { return nil }
            return await thumbnails.snapshot(windowID: id, isAllowed: isWanted)
        }
    }
}
