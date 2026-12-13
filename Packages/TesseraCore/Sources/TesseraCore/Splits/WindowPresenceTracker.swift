import Foundation

/// Tracks which processes have standard windows visible on the current Space so Tessera can recognise when a
/// background or menu-bar app (such as a Tauri or Electron tray app) re-shows an ordered-out window before activating.
public struct WindowPresenceTracker: Equatable, Sendable {
    public struct Context: Equatable, Sendable {
        public let topologyVersion: UInt64
        public let workspaces: [String: UInt64]
        public let spaceChangeGeneration: UInt64

        public init(topologyVersion: UInt64, workspaces: [String: UInt64], spaceChangeGeneration: UInt64) {
            self.topologyVersion = topologyVersion
            self.workspaces = workspaces
            self.spaceChangeGeneration = spaceChangeGeneration
        }
    }

    private struct Appearance: Equatable, Sendable {
        let ids: Set<UInt32>
        let at: Date
    }

    /// How long a freshly observed empty-to-visible transition stays claimable if the 1-second timer beats activation.
    public static let recentAppearanceWindow: TimeInterval = 1.5
    /// Quiet window after a Space change when per-display Space IDs are unavailable.
    public static let fallbackSpaceCooldown: TimeInterval = 1.5

    private var context: Context?
    private var visibleByPID: [Int32: Set<UInt32>] = [:]
    private var hiddenPIDs: Set<Int32> = []
    private var recentlyAppeared: [Int32: Appearance] = [:]
    private var spaceChangeGeneration: UInt64 = 0
    private var lastSpaceChange: Date?

    public init() {}

    /// Clears all recorded presence (for example, when watchers stop).
    public mutating func reset() {
        context = nil
        visibleByPID = [:]
        hiddenPIDs = []
        recentlyAppeared = [:]
        lastSpaceChange = nil
    }

    /// Discards the prior Space snapshot when displays or Spaces change so windows already open on another Space
    /// are never mistaken for newly reopened windows.
    public mutating func invalidateForContextChange(spaceChanged: Bool, now: Date = Date()) {
        if spaceChanged {
            spaceChangeGeneration &+= 1
            lastSpaceChange = now
        }
        context = nil
        visibleByPID = [:]
        hiddenPIDs = []
        recentlyAppeared = [:]
    }

    /// Records `pid` as hidden (`⌘H`) immediately so an immediate unhide never looks like a tray reopen.
    public mutating func markHidden(_ pid: Int32) {
        hiddenPIDs.insert(pid)
        visibleByPID[pid] = nil
        recentlyAppeared[pid] = nil
    }

    /// Clears any pending appearance for a newly unhidden app; `hiddenPIDs` clears once its windows are synced back.
    public mutating func markUnhidden(_ pid: Int32) {
        recentlyAppeared[pid] = nil
    }

    /// Records the standard Layer-0 windows currently visible on screen and which regular apps are hidden (`⌘H`).
    public mutating func record(visibleByPID: [Int32: Set<UInt32>], hiddenPIDs: Set<Int32>,
                                topologyVersion: UInt64, workspaces: [String: UInt64], now: Date = Date()) {
        let nextContext = Context(topologyVersion: topologyVersion, workspaces: workspaces,
                                  spaceChangeGeneration: spaceChangeGeneration)
        let filtered = visibleByPID.filter { !$0.value.isEmpty }
        if context == nextContext {
            pruneRecent(now: now)
            for (pid, ids) in filtered {
                if (self.visibleByPID[pid] ?? []).isEmpty,
                   !self.hiddenPIDs.contains(pid), !hiddenPIDs.contains(pid) {
                    recentlyAppeared[pid] = Appearance(ids: ids, at: now)
                }
            }
            for pid in Array(recentlyAppeared.keys) where filtered[pid] == nil || hiddenPIDs.contains(pid) {
                recentlyAppeared[pid] = nil
            }
        } else {
            recentlyAppeared = [:]
        }
        self.visibleByPID = filtered
        self.hiddenPIDs = hiddenPIDs
        self.context = nextContext
    }

    /// Syncs a single process's visible window set without claiming a tray reopen.
    public mutating func sync(pid: Int32, visible: Set<UInt32>, isHidden: Bool,
                              topologyVersion: UInt64, workspaces: [String: UInt64]) {
        guard matchesCurrentContext(topologyVersion: topologyVersion, workspaces: workspaces) else { return }
        if visible.isEmpty { visibleByPID[pid] = nil } else { visibleByPID[pid] = visible }
        if isHidden { hiddenPIDs.insert(pid) } else { hiddenPIDs.remove(pid) }
        recentlyAppeared[pid] = nil
    }

    /// Returns true once when `pid` had no visible standard window on this Space (or just transitioned from empty
    /// within `recentAppearanceWindow`), was not hidden (`⌘H`), no Space or topology change occurred since, and
    /// `nowVisible` is now non-empty. Always updates recorded presence for `pid` on a matching context.
    public mutating func consumeTrayReopen(pid: Int32, nowVisible: Set<UInt32>, isHidden: Bool,
                                           topologyVersion: UInt64, workspaces: [String: UInt64],
                                           now: Date = Date()) -> Bool {
        pruneRecent(now: now)
        guard matchesCurrentContext(topologyVersion: topologyVersion, workspaces: workspaces) else { return false }
        if workspaces.isEmpty, let changed = lastSpaceChange,
           now.timeIntervalSince(changed) < Self.fallbackSpaceCooldown {
            return false
        }
        if isHidden || hiddenPIDs.contains(pid) {
            if !nowVisible.isEmpty, !isHidden {
                visibleByPID[pid] = nowVisible
                hiddenPIDs.remove(pid)
            }
            recentlyAppeared[pid] = nil
            return false
        }
        guard !nowVisible.isEmpty else {
            visibleByPID[pid] = nil
            recentlyAppeared[pid] = nil
            return false
        }
        let wasEmpty = (visibleByPID[pid] ?? []).isEmpty
        let wasRecent = recentlyAppeared[pid].map { !$0.ids.isDisjoint(with: nowVisible) } ?? false
        visibleByPID[pid] = nowVisible
        recentlyAppeared[pid] = nil
        return wasEmpty || wasRecent
    }

    private func matchesCurrentContext(topologyVersion: UInt64, workspaces: [String: UInt64]) -> Bool {
        guard let previous = context else { return false }
        return previous.topologyVersion == topologyVersion
            && previous.workspaces == workspaces
            && previous.spaceChangeGeneration == spaceChangeGeneration
    }

    private mutating func pruneRecent(now: Date) {
        recentlyAppeared = recentlyAppeared.filter { now.timeIntervalSince($0.value.at) < Self.recentAppearanceWindow }
    }
}
