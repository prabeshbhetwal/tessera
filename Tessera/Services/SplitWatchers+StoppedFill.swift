import AppKit
import TesseraCore

/// Stopping a gap being filled while a dropped window needs its display, and taking it up again if the drop is called off.
extension SplitWatchers {
    /// A fill whose windows are moving, or were when a drop stopped them.
    struct MovingFill {
        /// Its `fillIDs`; another one there now means that this fill is already on its way out.
        let id: UUID?
        /// Where the windows stood before the fill moved any: its goals are worked out from here.
        var group: ManagedWindowGroup
        /// The undo step it had left when it stopped.
        var batch: Int?
    }

    /// Only fills already moving windows stop: they would resize the window just dropped. One still waiting keeps waiting.
    func stopMovingFills() {
        for (origin, fill) in movingFills where fill.id == fillIDs[origin.display] {
            let display = origin.display
            pendingFills[display]?.cancel()
            pendingFills[display] = nil
            fillIDs[display] = nil
            fillGroups[display] = nil
            stoppedFills[origin] = fill
        }
    }

    /// The drop is over. A stopped fill carries on unless the drop, or something newer, has arranged its display.
    func resumeStoppedFills() {
        for origin in stoppedFills.keys {
            if workspaceStore[origin]?.recoveryPending == true { resumeWorkspace(origin) } else { stoppedFills[origin] = nil }
        }
    }

    /// Moves the windows of a fill from `group` to `goals`. One that takes up a stopped fill joins its undo step, so one
    /// ⌃⌥Z still puts everything back.
    func moveFill(_ group: ManagedWindowGroup, origin: SplitWorkspaceStore.Key,
                   move: () async -> GroupMoveResult) async -> GroupMoveResult {
        let earlier = stoppedFills.removeValue(forKey: origin)
        let firstBatch = earlier?.batch ?? workspaceStore[origin]?.recovery?.batch
        let activeID = fillIDs[origin.display]
        movingFills[origin] = MovingFill(id: activeID, group: earlier?.group ?? group, batch: firstBatch)
        beginOwnMove()
        var result = await move()
        endOwnMove()  // re-arms the watchers from where the windows ended up
        if movingFills[origin]?.id == activeID { movingFills[origin] = nil }
        if let first = firstBatch {
            if let batch = result.batch { result.undoMarker = await windows.joinBatch(batch, to: first) }
            result.batch = first
        }
        stoppedFills[origin]?.batch = result.batch
        return result
    }

    /// `left` as it stood before a stopped fill moved any of it.
    func beforeStoppedFill(_ left: ManagedWindowGroup, origin: SplitWorkspaceStore.Key) -> ManagedWindowGroup {
        guard let group = stoppedFills[origin]?.group else { return left }
        return Self.placing(left, as: group)
    }

    /// `left`, each window with its frame in `group`.
    static func placing(_ left: ManagedWindowGroup, as group: ManagedWindowGroup) -> ManagedWindowGroup {
        left.map { entry in (entry.window, group.first { $0.window == entry.window }?.frame ?? entry.frame) }
    }
}
