import ApplicationServices
import TesseraCore

/// The sizes windows have refused and taken, kept while their app runs, so a preview doesn't show one at a size it won't take.
struct WindowSizeHistory {
    /// `asked` once Tessera has given the window a size; until then only its own sizes are known.
    private var windows: [WindowUndoHistory.Key: (pid: pid_t, limits: WindowSizeLimits, asked: Bool)] = [:]
    /// What each app's last window refused. By process, so a new run of the app starts with nothing known.
    private var apps: [pid_t: WindowSizeLimits] = [:]

    /// A window that hasn't been asked for a size yet is taken to refuse what the app's last one refused.
    func limits(of window: WindowRef) -> WindowSizeLimits {
        guard let known = windows[WindowService.key(for: window)] else { return apps[window.pid] ?? WindowSizeLimits() }
        guard !known.asked, var limits = apps[window.pid] else { return known.limits }
        limits.saw(known.limits.smallest)
        return limits
    }

    mutating func learn(_ window: WindowRef, asked: CGSize, landed: CGSize) {
        var limits = limits(of: window)
        limits.learn(asked: asked, landed: landed, shortfall: WindowService.constrainedShortfall)
        store(limits, of: window, asked: true)
        apps[window.pid] = limits.refusals
    }

    mutating func saw(_ window: WindowRef, at size: CGSize) {
        let known = windows[WindowService.key(for: window)]
        var limits = known?.limits ?? WindowSizeLimits()
        limits.saw(size)
        store(limits, of: window, asked: known?.asked ?? false)
    }

    /// The app quit.
    mutating func forget(pid: pid_t) {
        windows = windows.filter { $0.value.pid != pid }
        apps[pid] = nil
    }

    private mutating func store(_ limits: WindowSizeLimits, of window: WindowRef, asked: Bool) {
        let key = WindowService.key(for: window)
        // shortcut: starts again at 500 windows; drop the oldest instead if limits are ever saved.
        if windows.count >= 500, windows[key] == nil {
            windows.removeAll()
            apps.removeAll()
        }
        windows[key] = (window.pid, limits, asked)
    }
}

/// A window on screen, as the window server lists it.
struct WindowInSight: Equatable, Sendable {
    let id: CGWindowID
    let frame: CGRect
}

/// Reads for the snap preview. They run on a queue of their own, so no move ever queues behind one.
extension WindowService {
    private static let previewQueue = DispatchQueue(
        label: "com.prabeshbhetwal.Tessera.snap-preview", qos: .userInitiated, attributes: .concurrent)

    /// Cancelling lets the caller go at once. A read that hasn't started is skipped; one already with an app ends within
    /// `timeout` (0.3 s), holding up only its own thread.
    private static func previewRead<Value: Sendable>(_ read: @escaping @Sendable () -> Value?) async -> Value? {
        let completion = ScanCompletion<Value?>(empty: nil)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard completion.arm(continuation) else { return }
                previewQueue.async { if !completion.isCancelled { completion.resume(returning: read()) } }
            }
        } onCancel: {
            completion.cancel()
        }
    }

    /// `frame(of:)` for a preview.
    nonisolated func previewFrame(of window: WindowRef, primaryHeight: CGFloat) async -> CGRect? {
        await Self.previewRead { [readFrame] in
            AXUIElementSetMessagingTimeout(window.element, Self.timeout)
            return readFrame(window).flatMap { AX.isUsableFrame($0) ? CoordinateSpace.fromAX($0, primaryHeight: primaryHeight) : nil }
        }
    }

    /// Other apps' windows on screen, front to back. Asks the window server only, never an app, so it is cheap enough to
    /// repeat while the Ring is open: any window that opens, closes, moves or changes order makes it differ.
    nonisolated func windowsInSight() async -> [WindowInSight]? {
        await Self.previewRead { [windowRows] in
            let ownPID = ProcessInfo.processInfo.processIdentifier
            return windowRows().compactMap { row in
                guard (row[kCGWindowLayer as String] as? Int) == 0,
                      let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                      let id = row[kCGWindowNumber as String] as? CGWindowID,
                      let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                      let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
                return WindowInSight(id: id, frame: frame)
            }
        }
    }

    /// The sizes each window is known to refuse and take, or nil while Tessera is still moving one of them.
    func restingLimits(of windows: [(window: WindowRef, frame: CGRect)]) -> [WindowSizeLimits]? {
        guard !windows.contains(where: { isMoving(Self.key(for: $0.window)) }) else { return nil }
        return windows.map {
            sizes.saw($0.window, at: $0.frame.size)
            return sizes.limits(of: $0.window)
        }
    }

    func forgetSizes(pid: pid_t) { sizes.forget(pid: pid) }
}
