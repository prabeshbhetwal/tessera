import AppKit
import os
import TesseraCore

/// What only the system can say about another app's process and the windows it doesn't show. The native checks replace it.
struct WindowFacts: Sendable {
    /// `nil` asks the app itself.
    var hasMinimised: (@Sendable (pid_t) -> Bool)?
    /// Whether a window belongs to any desktop. A background tab, or a window an app keeps for later, doesn't. `nil` when
    /// macOS doesn't say.
    var isOnADesktop: @Sendable (CGWindowID) -> Bool? = SPI.isOnADesktop
    /// When the process started, in seconds since 1970; `nil` when there is no such process.
    var started: @Sendable (pid_t) -> Double? = WindowFacts.startTime

    /// The window numbers an app lists: minimised ones too, but not those on other desktops. `nil` when it doesn't answer.
    var listedWindows: @Sendable (pid_t) -> [CGWindowID?]? = WindowFacts.askForWindows
    var isHidden: @Sendable (pid_t) -> Bool = { NSRunningApplication(processIdentifier: $0)?.isHidden == true }

    func starts(_ pids: some Sequence<pid_t>) -> [pid_t: Double] {
        var starts: [pid_t: Double] = [:]
        for pid in Set(pids) { starts[pid] = started(pid) }
        return starts
    }

    static func askForWindows(_ pid: pid_t) -> [CGWindowID?]? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, WindowService.timeout)
        return (AX.value(app, kAXWindowsAttribute) as? [AXUIElement])?.map { SPI.windowID(of: $0) }
    }

    static func startTime(_ pid: pid_t) -> Double? {
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard pid > 0, sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_starttime
        return Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
    }
}

/// The windows a command has put somewhere else. A window its command put back again isn't one of them.
final class PlacedWindows: Sendable {
    private struct Move { let from: CGRect; var to: CGRect }
    /// Restore My Desk is moving them. Work it starts that outlives it, such as automatic tiling, isn't its own move.
    private let restoring: OSAllocatedUnfairLock<Bool>
    private let moves = OSAllocatedUnfairLock(initialState: [OpenWindow.Identity: Move]())

    init(isRestoring: Bool = false) { restoring = OSAllocatedUnfairLock(initialState: isRestoring) }

    var isRestoring: Bool { restoring.withLock { $0 } }
    func finish() { restoring.withLock { $0 = false } }

    func note(_ window: WindowRef, from: CGRect, to: CGRect) {
        guard let id = window.windowID else { return }
        moves.withLock { $0[.init(pid: window.pid, windowID: id), default: Move(from: from, to: to)].to = to }
    }

    /// Where each of them is now.
    var windows: [OpenWindow.Identity: CGRect] {
        moves.withLock { $0.filter { !WindowService.near($0.value.from, $0.value.to) }.mapValues(\.to) }
    }
}
