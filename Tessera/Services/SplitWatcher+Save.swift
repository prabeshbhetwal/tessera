import AppKit
import TesseraCore

@MainActor
extension SplitWatcher {
    /// Watching a window of the app with this process ID.
    func watches(pid: pid_t) -> Bool { watched.contains { $0.pid == pid } }

    /// Watching exactly these windows.
    func watches(_ group: [(window: WindowRef, frame: CGRect)]) -> Bool {
        group.count == watched.count && group.allSatisfy { entry in watched.contains(entry.window) }
    }

    /// Learns how `found` sit on `display` and saves that as the split for these apps there. With `onlyIfChanged`, a
    /// repeat layout is only written if it adds evidence of a manual resize. Without it the user asked for this split
    /// (Remember Split), so it is pinned.
    func save(_ found: [(window: WindowRef, frame: CGRect)], display: DisplayContext, onlyIfChanged: Bool = false,
              resizedByHand: WindowRef? = nil)
        -> Result<(key: SplitKey, changed: Bool), SplitRejection> {
        guard !display.id.hasTransientStorageKey else { return .failure(.ambiguousDisplay) }
        let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
        let frames = found.map { (bundleID: $0.window.bundleID, frame: $0.frame) }
        let learned = SplitLearner.learn(frames, usable: usable, gap: display.profile.gap)
        return learned.flatMap { slots in
            let key = SplitKey(found, on: display)
            // A temporary slot belongs to the absent app. Only Remember Split may
            // save that space as part of the other apps' arrangement.
            if onlyIfChanged, !reservedFrames().isEmpty { return .success((key, false)) }
            let stored = SplitMemory.lookup(key, in: model.settings.learnedSplits)
            var split = LearnedSplit(key: key, slots: slots, updated: Date(), resizePreferences: stored?.resizePreferences,
                                     gap: display.profile.gap, usableSize: usable.size,
                                     pinned: onlyIfChanged ? nil : true)
            if let resizedByHand, let bundleID = resizedByHand.bundleID,
               let frame = found.first(where: { $0.window == resizedByHand })?.frame {
                let slot = Slot(bundleID: bundleID, rect: UnitRect(frame.intersection(usable), in: usable))
                split.recordResize(slot, usable: usable)
            }
            if onlyIfChanged, let stored, stored.following(gap: display.profile.gap, usable: usable).matches(slots, usable: usable),
               stored.resizePreferences == split.resizePreferences {
                return .success((key, false))
            }
            let splits = SplitMemory.upsert(split, into: model.settings.learnedSplits)
            guard SplitMemory.lookup(key, in: splits)?.slots == slots else { return .failure(.memoryFull) }
            // Remember Split is the user's own change, so it replaces what was planned for the display.
            if onlyIfChanged { model.learn(splits) } else { model.settings.learnedSplits = splits }
            return .success((key, true))
        }
    }
}

extension SplitKey {
    /// The key for `group` on `display`, shared by Tile, Remember and the watcher.
    init(_ group: [(window: WindowRef, frame: CGRect)], on display: DisplayContext) {
        self.init(display: display.id.storageKey, bundleIDs: group.map(\.window.bundleID))
    }
}
