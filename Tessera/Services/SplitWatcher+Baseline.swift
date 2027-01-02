import AppKit
import TesseraCore

/// Keeping the watched group's baseline and mutation context current, reading the group back, and moving its
/// neighbours after a hand adjustment. Kept apart from `SplitWatcher.swift` for its line limit.
extension SplitWatcher {
    /// Updates a known group without a gap in its close/minimise subscriptions.
    func updateBaseline(_ group: [(window: WindowRef, frame: CGRect)], learns: Bool) {
        cancelAdjustment()
        self.learns = learns
        baseline = group
        watchContext = WindowMutationScope.ticket ?? windows.mutationContext.capture()
    }

    func renewContext(_ ticket: WindowMutationContext.Ticket) {
        cancelAdjustment()
        watchContext = ticket
        refreshBaseline()
    }
    /// A Space or layout bump sampled since the watch began leaves the same group unwatched in effect (`currentGroup`
    /// answers nil); a re-arm that finds the group unchanged renews it.
    func renewIfStale(_ ticket: WindowMutationContext.Ticket) {
        guard let key, let old = watchContext, !windows.mutationContext.isCurrent(old, on: [key.display]) else { return }
        renewContext(ticket)
    }
    func acceptHandContext(_ ticket: WindowMutationContext.Ticket) { watchContext = ticket }

    /// Discards pre-command learning work without dropping lifecycle subscriptions.
    func cancelAdjustment() {
        generation += 1
        pending?.cancel()
        pending = nil
        baselineTask?.cancel()
        baselineTask = nil
        baselineTaskID = nil
        adjusting = false
        handWindow = nil
        resizedByHand = nil
        autoReflows = []
        refusedReflows = 0
        unansweredLooks = 0
    }

    enum GroupRead {
        case found(display: DisplayContext, visible: ManagedWindowGroup)
        /// The display is gone, or its windows are no longer the watched group.
        case gone
        /// An app didn't answer, so this look can't tell.
        case unanswered

        var found: (display: DisplayContext, visible: ManagedWindowGroup)? {
            if case let .found(display, visible) = self { (display, visible) } else { nil }
        }
    }

    /// The watched display as it is now (so a gap or padding edited since the watch began counts) and the windows on it.
    func currentGroup() async -> GroupRead {
        guard let key, let ticket = watchContext,
              windows.mutationContext.isCurrent(ticket, on: [key.display], refreshSpaces: true),
              let display = displays.displays.first(where: { $0.id.storageKey == key.display }), ticket.topology.contains(display) else { return .gone }
        let group: ManagedWindowGroup?, unanswered: Bool
        if windows.hasVisibleOverride {
            let read = await windows.visibleWindowsCounted(on: display.frame, primaryHeight: ticket.topology.primaryHeight,
                                                           excluding: model.settings.tilingExcludedBundleIDs)
            group = SplitWatchers.managedJoinWindows(in: read.found, cohort: watched)
            unanswered = read.skipped > 0
        } else {
            (group, unanswered) = await windows.watchedGroup(watched, on: display.frame, primaryHeight: ticket.topology.primaryHeight,
                                                             excluding: model.settings.tilingExcludedBundleIDs)
        }
        guard windows.mutationContext.isCurrent(ticket, on: [key.display], refreshSpaces: true) else { return .gone }
        guard let group, SplitKey(group, on: display) == key, watches(group) else { return unanswered ? .unanswered : .gone }
        return .found(display: display, visible: group)
    }

    /// When the person has changed exactly one window since `baseline`, moves the windows beside it to follow its new
    /// edges (`SplitReflow`) as one undo step, and makes where they landed the baseline: the next pass then sees no
    /// change unless the person adjusts again. Verified landings can be learned immediately. A held drag
    /// or a refused follower needs another observation before learning.
    func reflow(_ visible: [(window: WindowRef, frame: CGRect)], display: DisplayContext) async -> (frames: ManagedWindowGroup, verified: Bool)? {
        let before = visible.compactMap { entry in baseline.first { $0.window == entry.window }?.frame }
        let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
        guard let watchContext, model.settings.splitReflowsNeighbours, baseline.count == visible.count, before.count == visible.count,
              let goals = SplitReflow.framesWithinLimits(before: before, after: visible.map(\.frame), usable: usable,
                                                         gap: display.profile.gap) else { return nil }
        // Mid-drag: following a still-moving edge would leave the neighbours behind; the adjustment still waits.
        guard !mouseButtonsPressed() else { adjusting = true; return (visible, false) }
        guard visible.map(\.frame) != goals else { return nil }
        if handWindow == nil {
            autoReflows.removeAll { .now - $0 > .seconds(30) }
            // An app that keeps changing its own size is left as it is; one change soon after another waits its turn.
            guard autoReflows.count < 3 else { return nil }
            if let last = autoReflows.last, .now - last < .seconds(3) { return (visible, false) }
        }
        let reserved = reservedFrames()
        guard GroupTiling.keepsClear(goals, of: reserved) else { return nil }
        if handWindow == nil { autoReflows.append(.now) }
        let generation = self.generation
        onReflowBegan?()
        defer { onReflowEnded?() }
        // One ⌃⌥Z puts the neighbours back. The whole group, so a neighbour whose app keeps a larger size than its goal
        // pushes the dragged edge back rather than lie over it.
        let result = await WindowMutationScope.$handPause.withValue(HandPause(mouseDown: mouseButtonsPressed)) {
            await windows.moveTogetherDetailed(
                zip(visible, goals).map { (window: $0.window, goal: $1) }, primaryHeight: watchContext.topology.primaryHeight,
                duration: model.glideSeconds, gap: reserved.isEmpty ? display.profile.gap : nil,
                undoingIfRefused: reserved.isEmpty ? nil : visible.map(\.frame), expectedFrames: visible.map(\.frame),
                requiringExactLandings: !reserved.isEmpty,
                followingOnlyOverlaps: true, reserved: reserved)
        }
        // Moved again since they were read: the next pass measures from the same baseline.
        guard result.outcome != .preflightRefused else { return (visible, false) }
        let finals = zip(visible, result.landed).map { (window: $0.window, frame: $1 ?? $0.frame) }
        let verified = result.landed.allSatisfy { $0 != nil }
        let landedGroup: ManagedWindowGroup = zip(visible, result.landed).compactMap { entry, frame in
            frame.map { (entry.window, $0) }
        }
        if !landedGroup.isEmpty { onReflowMoved?(landedGroup) }
        if generation == self.generation {
            // A refusal is asked once more. Then where the windows stand is the arrangement, or every pass would ask again.
            // With nothing reserved the move keeps what did land, so a refusal shows only in `landed`.
            let refused = !verified && (result.outcome == .refused || result.outcome == .landed)
            if refused, refusedReflows == 0, !result.undone, result.overtaken.isEmpty {
                refusedReflows = 1
            } else {
                refusedReflows = 0
                baseline = finals
            }
            let changedIndex = visible.indices.first { !CommandExecutor.sameFrame(visible[$0].frame, before[$0]) }
            // A follower whose app refused didn't follow.
            let followed = visible.indices.filter { $0 != changedIndex && finals[$0].frame != visible[$0].frame }
            if !followed.isEmpty, let changedIndex {
                let kind = HelpEventKind.neighboursFollowed(
                    changed: HelpEvent.appName(visible[changedIndex].window),
                    followers: followed.map { HelpEvent.appName(visible[$0].window) })
                onHelpEvent?(.make(kind: kind, source: .hand, display: display,
                                   group: onScreenOrder(finals, portrait: display.range.isPortrait),
                                   split: nil, previous: nil, undoMarker: result.undoMarker))
            }
        }
        return (finals, verified)
    }
}
