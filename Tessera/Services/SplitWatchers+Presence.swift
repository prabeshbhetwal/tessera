import AppKit
import CoreGraphics
import TesseraCore

extension SplitWatchers {
    /// Read-only process and on-screen window queries; injectable for isolated reliability checks.
    struct ProcessProbe {
        var onScreenWindows: @MainActor () -> [pid_t: Set<CGWindowID>]?
        var hiddenPIDs: @MainActor () -> Set<pid_t>
        var appInfo: @MainActor (pid_t) -> (bundleID: String?, isHidden: Bool, isFrontmost: Bool)?
        var isRunning: @MainActor (pid_t) -> Bool = { NSRunningApplication(processIdentifier: $0)?.isTerminated == false }

        static let live = ProcessProbe(
            onScreenWindows: {
                let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
                guard !rows.isEmpty else { return nil }
                return SplitWatchers.onScreenWindowsByPID(from: rows)
            },
            hiddenPIDs: {
                Set(NSWorkspace.shared.runningApplications.compactMap { app -> pid_t? in
                    app.activationPolicy == .regular && app.isHidden ? app.processIdentifier : nil
                })
            },
            appInfo: { pid in
                guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
                return (app.bundleIdentifier, app.isHidden,
                        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid)
            }
        )
    }

    /// Standard visible Layer-0 window IDs grouped by owning PID (no Accessibility call).
    static func onScreenWindowsByPID(from rows: [[String: Any]]) -> [pid_t: Set<CGWindowID>] {
        var byPID: [pid_t: Set<CGWindowID>] = [:]
        for row in rows {
            guard row[kCGWindowLayer as String] as? Int == 0,
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                  let id = row[kCGWindowNumber as String] as? CGWindowID else { continue }
            let bounds = (row[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
            guard WindowInspection.mayBeVisible(row, bounds: bounds) else { continue }
            byPID[pid, default: []].insert(id)
        }
        return byPID
    }

    /// Layer-0 standard windows of `pid` on screen now, from the active probe (no Accessibility call).
    func currentOnScreenWindows(of pid: pid_t) -> Set<CGWindowID>? {
        probe.onScreenWindows().map { $0[pid] ?? [] }
    }

    /// Snapshots visible Layer-0 windows on the current Space for tray-reopen detection.
    func recordOnScreenPresence(rows: [[String: Any]]? = nil) {
        guard model.settings.learnSplits, model.settings.splitTilesNewWindow else { return }
        let visibleByPID: [pid_t: Set<CGWindowID>]?
        if let rows {
            visibleByPID = rows.isEmpty ? nil : Self.onScreenWindowsByPID(from: rows)
        } else {
            visibleByPID = probe.onScreenWindows()
        }
        guard let visibleByPID else { return }
        let ticket = windows.mutationContext.capture()
        presenceTracker.record(
            visibleByPID: visibleByPID, hiddenPIDs: probe.hiddenPIDs(),
            topologyVersion: ticket.topologyVersion, workspaces: ticket.workspaces)
    }

    /// True when `pid` has a minimised window whose space is intentionally kept empty (`splitOnMinimise == .leaveSpace`).
    func hasLeaveSpaceRestore(for pid: pid_t) -> Bool {
        currentWorkspaceKeys().contains { key in
            workspaceStore[key]?.restores.contains { $0.window.pid == pid && !$0.rejoin } == true
        }
    }
}
