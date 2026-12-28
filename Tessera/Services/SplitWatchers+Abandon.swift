import AppKit
import TesseraCore

/// Letting go of a recovery that can't finish, so its display is watched again and nothing moves long after the close.
extension SplitWatchers {
    /// Delayed retries a recovery gets after its first run of looks.
    static let recoveryRetryLimit = 2

    /// Leaves every window where it is, forgets the vacancy and watches the windows left.
    func abandonRecovery(_ left: ManagedWindowGroup, leaving: [WindowRef], on display: DisplayContext,
                         origin: SplitWorkspaceStore.Key, revision: UInt64?, because reason: StaticString) -> FillOutcome {
        guard !Task.isCancelled, workspaceStore[origin]?.revision == revision else { return .notYet }
        lifecycleLog.notice("Recovery abandoned: \(reason, privacy: .public)")
        workspaceStore.consumeReserved(leaving, at: origin)
        recoveredWorkspace(left, displayKey: display.id.storageKey)
        if left.count > 1 { watch(left, display: display) } else { watchers[display.id.storageKey]?.stop() }
        return .skipped
    }

    /// True when something other than Tessera moved a survivor since the recovery last saw it: the user has arranged
    /// the windows since the close. The first look only takes note of where they are.
    func survivorsMoved(_ left: ManagedWindowGroup, origin: SplitWorkspaceStore.Key, topology: WindowTopology) -> Bool {
        guard let record = workspaceStore[origin], record.recoveryPending else { return false }
        guard let seen = record.survivors, seen.topology == topology else {
            workspaceStore[origin]?.survivors = (left, topology)
            return false
        }
        return left.contains { entry in
            seen.group.contains { $0.window == entry.window && !WindowService.near($0.frame, entry.frame) }
        }
    }

    /// The group last watched here, when every other window left in `found` lies behind it. A window raised over it
    /// stopped its watch, and shows through a space left open once it is behind again.
    func groupInFront(of found: ManagedWindowGroup, at origin: SplitWorkspaceStore.Key) -> ManagedWindowGroup? {
        guard let last = workspaceStore[origin]?.group, last.count > 1,
              let group = Self.managedJoinWindows(in: found, cohort: last.map(\.window)), group.count == last.count else { return nil }
        return group
    }

    /// A window that didn't answer, standing where the group does, may still hold the space. One already known to lie
    /// behind the group doesn't count.
    func unreadWindowMayHoldSpace(_ unread: [CGRect], group: ManagedWindowGroup, origin: SplitWorkspaceStore.Key) -> Bool {
        let background = workspaceStore[origin]?.backgroundWindows.values.map(\.frame) ?? []
        return unread.contains { frame in
            group.contains { overlapsWindow($0.frame, frame) } && !background.contains { WindowService.near($0, frame) }
        }
    }
}
