import AppKit
import TesseraCore

/// Every window on every display at once, for named layouts and Restore My Desk.
struct DeskRead: Sendable {
    /// Front-most first. Only windows whose app can be named again later.
    let windows: ManagedWindowGroup
    /// The same windows, in the same order, as the layout rules see them.
    let open: [OpenWindow]
    /// Apps and windows that didn't answer.
    let skipped: Int
}

/// What the window server alone can say, without asking any app.
struct WindowServerRead: Equatable, Sendable {
    /// Every ordinary window of another app: on screen, minimised, hidden or on another desktop.
    var existing: Set<OpenWindow.Identity> = []
    var onScreen: [CGWindowID: CGRect] = [:]
}

extension WindowService {
    /// The windows Tile would consider, covered ones included, on all of `displays` or just out of their sight. Apps are
    /// asked once, however many displays there are.
    func readDesk(on displays: [DisplayContext], primaryHeight: CGFloat, excluding: Set<String>) async -> DeskRead {
        let everywhere = displays.reduce(CGRect.null) { $0.union($1.frame) }.insetBy(dx: -20_000, dy: -20_000)
        let read = await visibleWindowsCounted(on: everywhere, primaryHeight: primaryHeight, excluding: excluding,
                                               includeCovered: true)
        let windows = read.found.filter { $0.window.bundleID != nil }
        return DeskRead(windows: windows, open: windows.map { entry in
            OpenWindow(bundleID: entry.window.bundleID ?? "",
                       identity: entry.window.windowID.map { .init(pid: entry.window.pid, windowID: $0) }, frame: entry.frame)
        }, skipped: read.skipped)
    }

    /// One question to the window server, off the main thread and holding up no move.
    nonisolated func readWindowServer() async -> WindowServerRead {
        let rows = allWindowRows
        return await Task.detached(priority: .utility) {
            let ownPID = ProcessInfo.processInfo.processIdentifier
            var read = WindowServerRead()
            for row in rows() {
                guard (row[kCGWindowLayer as String] as? Int) == 0,
                      let id = row[kCGWindowNumber as String] as? CGWindowID,
                      let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID else { continue }
                read.existing.insert(.init(pid: pid, windowID: id))
                if row[kCGWindowIsOnscreen as String] as? Bool == true,
                   let bounds = row[kCGWindowBounds as String] as? NSDictionary {
                    read.onScreen[id] = CGRect(dictionaryRepresentation: bounds)
                }
            }
            return read
        }.value
    }
}
