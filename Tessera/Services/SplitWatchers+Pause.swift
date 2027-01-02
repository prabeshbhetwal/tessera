import Foundation
import TesseraCore

/// Pause Automatic Tiling: Tessera starts no move by itself (a join, a filled gap, a restored group). What the person
/// does still works: snaps with their balancing, tiles, Undo, and neighbours following a hand resize.
///
/// Every automatic mover checks `model.isTilingPaused` right before its move, with nothing awaited in between, so one
/// that has begun finishes as a whole and none begins after.
extension SplitWatchers {
    /// The decision log's word for a look that ended because automatic tiling is paused.
    static let paused = "paused"

    func setPaused(_ paused: Bool) {
        pendingUnpause?.cancel()
        pendingUnpause = nil
        guard paused != model.isTilingPaused else { return }
        guard !paused else { model.isTilingPaused = true; return }
        guard isMidChange else { return resumeAfresh() }
        pendingUnpause = Task { [weak self] in
            while let self, self.isMidChange {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            self?.pendingUnpause = nil
            self?.resumeAfresh()
        }
    }

    /// Starting afresh now would lose track of a move, or drop a hand resize that hasn't been followed and learned yet.
    private var isMidChange: Bool {
        ownMoves > 0 || (Array(watchers.values) + Array(soloObservers.values)).contains(where: \.hasPendingAdjustment)
    }

    /// Takes the windows as they are now. Whatever opened, closed or was minimised during the pause is forgotten rather
    /// than caught up on, so resuming moves nothing.
    private func resumeAfresh() {
        cancelPendingWork()
        startupRestore?.cancel()
        startupRestore = nil
        workspaceStore.removeAll()
        activeWorkspaceKeys = [:]
        watchedDisplays = [:]
        movingFills = [:]
        stoppedFills = [:]
        minimisedWindows.forgetAll()
        for watcher in watchers.values { watcher.stop() }
        stopSoloObservers()
        lastSoloMove = nil
        presenceTracker.reset()
        recordOnScreenPresence()
        model.isTilingPaused = false
        armSoon()
    }
}
