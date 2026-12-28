import ApplicationServices
import TesseraCore

/// The sizes windows have refused, kept while Tessera runs, so a preview never shows a window at one.
struct WindowSizeHistory {
    private var windows: [WindowUndoHistory.Key: WindowSizeLimits] = [:]
    private var apps: [String: WindowSizeLimits] = [:]

    /// A window that hasn't been asked for a size yet is taken to refuse what the app's last one refused.
    func limits(of window: WindowRef) -> WindowSizeLimits {
        windows[WindowService.key(for: window)] ?? window.bundleID.flatMap { apps[$0] } ?? WindowSizeLimits()
    }

    mutating func learn(_ window: WindowRef, asked: CGSize, landed: CGSize) {
        var limits = limits(of: window)
        limits.learn(asked: asked, landed: landed, shortfall: WindowService.constrainedShortfall)
        // shortcut: starts again at 500 windows; drop the oldest instead if limits are ever saved.
        if windows.count >= 500 { windows.removeAll() }
        windows[WindowService.key(for: window)] = limits
        if let bundleID = window.bundleID { apps[bundleID] = limits }
    }
}

extension WindowService {
    /// `frame(of:)` for a preview, read on the app's own lane: an app slow to answer never holds up a move of another.
    nonisolated func previewFrame(of window: WindowRef, primaryHeight: CGFloat) async -> CGRect? {
        await FrameWriteLane.run(for: window.pid) { [readFrame] in
            AXUIElementSetMessagingTimeout(window.element, Self.timeout)
            return readFrame(window).flatMap { AX.isUsableFrame($0) ? CoordinateSpace.fromAX($0, primaryHeight: primaryHeight) : nil }
        }
    }

    /// The sizes each window is known to refuse, or nil while Tessera is still moving one of them.
    func restingLimits(of windows: [WindowRef]) -> [WindowSizeLimits]? {
        guard !windows.contains(where: { isMoving(Self.key(for: $0)) }) else { return nil }
        return windows.map(sizes.limits)
    }
}
