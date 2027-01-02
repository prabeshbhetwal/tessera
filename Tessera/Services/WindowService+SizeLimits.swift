import AppKit
import ApplicationServices
import TesseraCore

/// The sizes windows have refused and taken, kept while their app runs, so a preview doesn't show one at a size it won't take.
struct WindowSizeHistory {
    /// `asked` once Tessera has given the window a size; until then only its own sizes are known.
    private var windows: [WindowUndoHistory.Key: (pid: pid_t, limits: WindowSizeLimits, asked: Bool)] = [:]
    /// What each app's last window refused. By process, so a new run of the app starts with nothing known.
    private var apps: [pid_t: WindowSizeLimits] = [:]
    /// Counts apps quitting, so a move that was under way then isn't recorded for a process ID that may be used again.
    private(set) var quits = 0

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
        quits += 1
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
    let pid: pid_t
    let frame: CGRect

    /// Other apps' ordinary windows in the window server's `rows`, front to back, in AppKit coordinates. `included` counts
    /// whatever its level. `withCovers` adds the windows that float above them (a palette, picture in picture), whatever
    /// their size, and leaves out ones nobody can see.
    static func list(_ rows: [[String: Any]], including included: CGWindowID? = nil, primaryHeight: CGFloat,
                     withCovers: Bool = false) -> [WindowInSight] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return rows.compactMap { row in
            guard let id = row[kCGWindowNumber as String] as? CGWindowID, let layer = row[kCGWindowLayer as String] as? Int,
                  layer == 0 || id == included || (withCovers && coverLayers.contains(layer)),
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            if id != included, (row[kCGWindowAlpha as String] as? Double).map({ $0 <= 0 }) == true { return nil }
            if withCovers, id != included, isSystemOverlay(pid) { return nil }
            return WindowInSight(id: id, pid: pid, frame: CoordinateSpace.fromAX(frame, primaryHeight: primaryHeight))
        }
    }

    /// Floating, utility and modal windows. The Dock, the menu bar, status items and overlays are all higher.
    private static let coverLayers = 1..<Int(CGWindowLevelForKey(.dockWindow))

    /// Drawn by macOS itself rather than a window someone opened.
    private static func isSystemOverlay(_ pid: pid_t) -> Bool {
        guard let owner = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return false }
        return ["com.apple.dock", "com.apple.WindowManager", "com.apple.controlcenter", "com.apple.notificationcenterui",
                "com.apple.systemuiserver", "com.apple.loginwindow", "com.apple.screencaptureui"].contains(owner)
    }
}

/// The lanes a preview reads apps on: never a move's, so no move queues behind one. Each app has at most one preview read
/// in progress, and those the Ring left waiting behind it are skipped when their turn comes.
enum PreviewReadLane {
    private static let queues = (0..<16).map {
        DispatchQueue(label: "com.prabeshbhetwal.Tessera.ax-preview.\($0)", qos: .userInitiated)
    }

    static func queue(for pid: pid_t) -> DispatchQueue { queues[Int(UInt32(bitPattern: pid) % UInt32(queues.count))] }
}

/// Reads for the snap preview.
extension WindowService {
    private static let windowListQueue = DispatchQueue(label: "com.prabeshbhetwal.Tessera.window-list", qos: .userInitiated)

    /// Cancelling lets the caller go at once. A read that hasn't started is skipped; one already with an app ends within
    /// `timeout` (0.3 s), holding up only its own thread.
    static func previewRead<Value: Sendable>(
        on queue: DispatchQueue, _ read: @escaping @Sendable () -> Value?) async -> Value? {
        let completion = ScanCompletion<Value?>(empty: nil)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard completion.arm(continuation) else { return }
                queue.async { if !completion.isCancelled { completion.resume(returning: read()) } }
            }
        } onCancel: {
            completion.cancel()
        }
    }

    /// `frame(of:)` for a preview.
    nonisolated func previewFrame(of window: WindowRef, primaryHeight: CGFloat) async -> CGRect? {
        await Self.previewRead(on: PreviewReadLane.queue(for: window.pid)) { [readFrame] in
            AXUIElementSetMessagingTimeout(window.element, Self.timeout)
            return readFrame(window).flatMap { AX.isUsableFrame($0) ? CoordinateSpace.fromAX($0, primaryHeight: primaryHeight) : nil }
        }
    }

    /// Other apps' ordinary windows on screen and `window`, front to back, in AppKit coordinates. Asks the window server
    /// only, never an app, so it is cheap enough to repeat while the Ring is open: any window that opens, closes, moves or
    /// changes order makes it differ.
    nonisolated func windowsInSight(including window: WindowRef, primaryHeight: CGFloat) async -> [WindowInSight]? {
        await Self.previewRead(on: Self.windowListQueue) { [windowRows] in
            WindowInSight.list(windowRows(), including: window.windowID, primaryHeight: primaryHeight)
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
