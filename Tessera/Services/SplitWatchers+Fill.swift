import AppKit
import TesseraCore

/// Closing a tiled window first restores the survivors' learned split or gives them space in preference order.
/// Without useful size evidence, a neighbour grows into the vacancy. One ⌃⌥Z puts them back.
extension SplitWatchers {
    /// Waits for the window list to drop the closed window, then fills its space; re-arms the watchers either way.
    /// Each display fills on its own, so an app quitting with windows on two displays fills both. A `minimised` window
    /// left the same way (`minimiseFillsGap`); only the help message differs.
    func fillSoon(_ group: ManagedWindowGroup, displayKey: String, minimised: Bool = false,
                  baselineAt: ContinuousClock.Instant = .now, origin: SplitWorkspaceStore.Key? = nil,
                  topology: WindowTopology? = nil, expectedRevision: UInt64? = nil) {
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        let origin = origin ?? activeWorkspaceKeys[displayKey] ?? workspaceKey(displayKey, ticket: ticket)
        guard !Task.isCancelled, windows.mutationContext.isCurrent(ticket, on: [displayKey], refreshSpaces: true) else { return }
        if let expectedRevision, workspaceStore[origin]?.revision != expectedRevision { return }
        if let previous = workspaceStore[origin], baselineAt < previous.baselineAt,
           !(expectedRevision != nil && previous.recovery?.baselineAt == baselineAt) { return }
        let sourceTopology = topology ?? workspaceStore[origin]?.topology ?? ticket.topology
        // A close starts afresh; a retry (which names the revision it continues) doesn't.
        if expectedRevision == nil || workspaceStore[origin]?.recovery == nil { workspaceStore[origin]?.recoveryRetries = 0 }
        if expectedRevision == nil { workspaceStore[origin]?.survivors = nil; stoppedFills[origin] = nil }
        let reserved = workspaceStore[origin].map { $0.project($0.reserved, into: sourceTopology) } ?? []
        let unresolved = workspaceStore[origin]?.recovery?.frames(in: sourceTopology) ?? []
        var merged = group
        for entry in reserved + unresolved where !merged.contains(where: { $0.window == entry.window }) { merged.append(entry) }
        workspaceStore.remember(merged, at: origin, topology: sourceTopology, baselineAt: baselineAt,
                                retainingReservations: true)
        workspaceStore[origin]?.recoveryPending = true
        workspaceStore[origin]?.recovery = .init(group: merged, topology: sourceTopology, baselineAt: baselineAt, minimised: minimised)
        workspaceStore[origin]?.pendingMinimised = minimised
        guard currentWorkspaceKeys().contains(origin),
              windows.mutationContext.isCurrent(ticket, on: [displayKey], refreshSpaces: true) else { return }
        let rebased = workspaceStore[origin]!.frames(in: ticket.topology)
        pendingFills[displayKey]?.cancel()
        let fillID = UUID()
        fillIDs[displayKey] = fillID
        fillGroups[displayKey] = merged
        lifecycleLog.notice("Recovery started: \(fillID.uuidString, privacy: .public), members \(group.count), minimised \(minimised)")
        pendingFills[displayKey] = Task { [weak self] in
            var outcome = "timedOut"
            defer {
                self?.lifecycleLog.notice("Recovery finished: \(fillID.uuidString, privacy: .public), outcome \(Task.isCancelled ? "cancelled" : outcome, privacy: .public)")
                if self?.fillIDs[displayKey] == fillID {
                    if !Task.isCancelled, outcome != "recovered" {
                        self?.workspaceStore[origin]?.retryAfter = .now + .seconds(5)
                    }
                    self?.pendingFills[displayKey] = nil
                    self?.fillIDs[displayKey] = nil
                    self?.fillGroups[displayKey] = nil
                }
            }
            await WindowMutationScope.$ticket.withValue(ticket) {
                await self?.noteSurvivors(at: origin, topology: ticket.topology)
                var group = rebased
                // Window and AX lists can lag a process exit. Retry for up to ten seconds with a bounded backoff. Waiting for
                // another fill's glide (slow snap speeds take seconds) doesn't use them up; `busy` only caps a stuck count.
                var (looks, busy) = (0, 0)
                let mouseDeadline = ContinuousClock.now + HandPause.limit
                while looks < 12, busy < 100 {
                    do { try await Task.sleep(for: looks < 3 ? SplitWatcher.settle : .seconds(1)) } catch { return }
                    guard let self else { return }
                    guard await self.mouseReleased(by: mouseDeadline) else {
                        if Task.isCancelled { return }
                        if outcome == "timedOut" { outcome = Self.mouseHeld }
                        break
                    }
                    switch await self.fill(group, displayKey: displayKey, minimised: minimised, baselineAt: baselineAt) {
                    case .moved(let finals):
                        outcome = "recovered"
                        self.fillGroups[displayKey] = finals
                        // The watch ended with the close, so a window closed during the glide went unseen: look once more.
                        (group, looks) = (finals, 11)
                    case .constrained(let finals):
                        outcome = "constrained"
                        self.fillGroups[displayKey] = finals
                        (group, looks) = (finals, 11)
                    case .partial(let finals):
                        outcome = "partial"
                        self.fillGroups[displayKey] = finals
                        looks = 12
                    case .suspended:
                        outcome = "suspended"
                        self.fillGroups[displayKey] = []
                        looks = 12
                    case .busy: busy += 1
                    case .notYet: looks += 1
                    case .skipped:
                        if outcome != "recovered" && outcome != "constrained" { outcome = "skipped" }
                        looks = 12
                    }
                }
                if busy >= 100, outcome != "recovered" { outcome = "busyTimeout" }
                self?.armSoon(after: .zero)
            }
        }
    }

    enum FillOutcome {
        /// The windows left, where they ended up.
        case moved([(window: WindowRef, frame: CGRect)])
        case constrained(ManagedWindowGroup), partial(ManagedWindowGroup)
        case busy, notYet, skipped, suspended
    }

    /// `.busy` while Tessera is moving windows or a mouse button is held; `.notYet` while no window of `group` has left the window list;
    /// `.skipped` when the setting is off, a window joined or wandered onto the display since, or nothing beside the
    /// space can cover it.
    private func fill(_ initialGroup: ManagedWindowGroup, displayKey: String, minimised: Bool, baselineAt: ContinuousClock.Instant) async
        -> FillOutcome {
        let settings = model.settings
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        let origin = workspaceKey(displayKey, ticket: ticket)
        let record = workspaceStore[origin]
        var revision = record?.revision
        let reserved = record.map { $0.project($0.reserved, into: ticket.topology) } ?? []
        let group = initialGroup + reserved.filter { entry in !initialGroup.contains { $0.window == entry.window } }
        guard windows.mutationContext.isCurrent(ticket, on: [displayKey], refreshSpaces: true) else { return .skipped }
        guard !model.isTilingPaused, settings.learnSplits, settings.splitFillsClosedGap, !group.isEmpty,
              let display = displays.displays.first(where: { $0.id.storageKey == displayKey }) else {
            workspaceStore[origin]?.recoveryPending = false
            return .skipped
        }
        guard ticket.topology.contains(display) else { return .notYet }
        guard ownMoves == 0 else { return .busy }
        // Front-most first, so the most recently used window comes first.
        let read = await windows.visibleWindowsCounted(on: display.frame, primaryHeight: ticket.topology.primaryHeight,
                                                      excluding: settings.tilingExcludedBundleIDs, retaining: group.map(\.window))
        let visible = read.found
        let members = group.map(\.window)
        var left = visible.filter { members.contains($0.window) }
        let excluded = members.filter { settings.tilingExcludedBundleIDs.contains($0.bundleID ?? "") }
        guard excluded.isEmpty else {
            return abandonRecovery(left, leaving: excluded, on: display, origin: origin, revision: revision, because: "excluded app")
        }
        let moved = survivorsMoved(left, origin: origin, topology: ticket.topology)
        guard !unreadWindowMayHoldSpace(read.unread, frames: group.map(\.frame), origin: origin) else { return .notYet }
        let absent = group.filter { entry in !left.contains { $0.window == entry.window } }
        var closed: [(window: WindowRef, frame: CGRect)] = []
        var miniRefs: [WindowRef] = []
        var protected: ManagedWindowGroup = []
        var protectedMinis: [WindowRef] = []
        var closedRefs: [WindowRef] = [], strayed: [WindowRef] = []
        for entry in absent {
            let removal: Bool?
            if record?.closedReservations.contains(entry.window) == true { removal = false }
            else { removal = await windows.removalKind(of: entry.window) }
            guard !Task.isCancelled, windows.mutationContext.isCurrent(ticket, on: [displayKey], refreshSpaces: true), layoutSettingsMatch(settings, on: displayKey),
                  displays.displays.first(where: { $0.id.storageKey == displayKey }) == display else { return .notYet }
            if let removal {
                if removal, !settings.minimiseFillsGap { protected.append(entry); protectedMinis.append(entry.window) }
                else if !removal, settings.splitOnCloseKeepsRunning == .leaveSpace,
                        NSRunningApplication(processIdentifier: entry.window.pid)?.isTerminated == false {
                    protected.append(entry); closedRefs.append(entry.window)
                } else {
                    closed.append(entry)
                    if removal { miniRefs.append(entry.window) } else { closedRefs.append(entry.window) }
                }
            }
            else {
                // Losing an AX response is not a removal; wait before taking this member's space.
                if NSRunningApplication(processIdentifier: entry.window.pid)?.isHidden == true { protected.append(entry); continue }
                let frame = await windows.frame(of: entry.window)
                guard !Task.isCancelled, windows.mutationContext.isCurrent(ticket, on: [displayKey], refreshSpaces: true), layoutSettingsMatch(settings, on: displayKey),
                      displays.displays.first(where: { $0.id.storageKey == displayKey }) == display else { return .notYet }
                if let frame, !display.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) { strayed.append(entry.window); continue }
                return .notYet
            }
        }
        for index in closed.indices {
            if let latest = await windows.placement(of: closed[index].window, after: baselineAt,
                                                    primaryHeight: ticket.topology.primaryHeight) {
                closed[index].frame = latest
            }
        }
        for index in protected.indices {
            if let latest = await windows.placement(of: protected[index].window, after: baselineAt,
                                                    primaryHeight: ticket.topology.primaryHeight) { protected[index].frame = latest }
        }
        // Nothing below suspends before the move begins.
        guard !Task.isCancelled, ownMoves == 0, !mouseDown() else { return .busy }
        guard !model.isTilingPaused else {
            workspaceStore[origin]?.recoveryPending = false
            return .skipped
        }
        // Revalidate after the last AX await, before policy-dependent exits as well as moves.
        guard windows.mutationContext.isCurrent(ticket, on: [displayKey], refreshSpaces: true), layoutSettingsMatch(settings, on: displayKey),
              displays.displays.first(where: { $0.id.storageKey == displayKey }) == display,
              workspaceStore[origin]?.revision == revision else { return .notYet }
        workspaceStore.reserve(protected, at: origin, closed: closedRefs)
        for ref in protectedMinis { trackMinimised(ref, others: left.map(\.window), displayKey: displayKey, rejoin: false) }
        // A closed member's window ID is new again if the app shows that same window later (Dock reopen).
        lifecycle.forget(closedRefs)
        for ref in closedRefs where !left.isEmpty {
            if let bundle = ref.bundleID { closedOutOf[bundle, default: [:]][displayKey] = left.map(\.window) }
        }
        guard strayed.isEmpty else {
            return abandonRecovery(left, leaving: strayed + closed.map(\.window), on: display, origin: origin,
                                   revision: workspaceStore[origin]?.revision, because: "a window moved to another display")
        }
        guard !closed.isEmpty else {
            if !protected.isEmpty { recoveredWorkspace(left, displayKey: displayKey); return .skipped }
            return .notYet
        }
        if left.isEmpty {
            if protected.isEmpty { recoveredWorkspace([], displayKey: displayKey); return .skipped }
            workspaceStore.remember([], at: origin, topology: ticket.topology, baselineAt: .now)
            workspaceStore[origin]?.recoveryPending = true
            return .suspended
        }
        guard !moved, revealedBackgroundWindows(in: visible, group: group, departed: closed, origin: origin) else {
            return abandonRecovery(left, leaving: closed.map(\.window), on: display, origin: origin,
                                   revision: workspaceStore[origin]?.revision,
                                   because: moved ? "a remaining window has moved" : "unrelated exposed window")
        }

        let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
        var used: Set<SplitKey> = []
        func preferredFrames(_ windows: ManagedWindowGroup, previousFrames: [CGRect]) -> [CGRect]? {
            let restored = SplitRestoration.restore(
                windows: windows.map { (bundleID: $0.window.bundleID, frame: $0.frame) },
                usable: usable, gap: display.profile.gap, portrait: display.range.isPortrait,
                display: displayKey, splits: settings.learnedSplits.map { $0.following(gap: display.profile.gap, usable: usable) },
                previousFrames: previousFrames)
            used = restored?.used ?? []
            return restored?.frames
        }
        let live = left
        left = beforeStoppedFill(left, origin: origin)
        let current = left.map(\.frame)
        let previousFrames = current + closed.map(\.frame)
        let preCloseCovered = LearnedSplit.coverage(of: previousFrames, in: usable, gap: display.profile.gap) >= SplitBalancer.fullCoverageThreshold
        let preCloseStacked = previousFrames.indices.contains { i in
            previousFrames.indices.dropFirst(i + 1).contains { j in
                let a = previousFrames[i], b = previousFrames[j]
                return min(a.maxX, b.maxX) - max(a.minX, b.minX) > SplitLearner.overlapTolerance
                    && min(a.maxY, b.maxY) - max(a.minY, b.minY) > SplitLearner.overlapTolerance
            }
        }
        let slack = display.profile.gap + 8
        let allFullCross = previousFrames.allSatisfy { frame in
            display.range.isPortrait
                ? abs(frame.width - usable.width) <= slack
                : abs(frame.height - usable.height) <= slack
        }
        // Skip stale gapped learned splits when closing out of a full or corner layout so empty corners never return,
        // and never apply a solo split when closing down to a lone unreserved survivor.
        let rawLearned = protected.isEmpty && left.count > 1
            ? SplitMemory.lookup(SplitKey(left, on: display), in: settings.learnedSplits)?
                .following(gap: display.profile.gap, usable: usable) : nil
        let learned: [CGRect]? = if let split = rawLearned,
                                    !preCloseCovered || SplitBalancer.hasFullCoverage(split, usable: usable, gap: display.profile.gap) {
            settings.learnedFrames(for: left, display: display)
        } else { nil }
        let balancerPlan = protected.isEmpty && (left.count == 1 || !preCloseStacked || !allFullCross)
            ? SplitBalancer.rebalanceAfterClose(survivors: current, closed: closed.map(\.frame),
                                                usable: usable, gap: display.profile.gap, portrait: display.range.isPortrait)
            : nil
        var preferred: [CGRect]?
        var usedLearned = false
        var goals = current
        var rebuiltGrid = false
        let solo = protected.isEmpty && left.count == 1
        let soloPolicy = solo ? settings.effectiveSoloLayout(on: display) : nil
        if let soloPolicy {
            // Solo preferences never consult the multi-window history, even for a stacked corner.
            goals = [soloPolicy.target(for: left[0].window.bundleID, current: current[0], usable: usable) ?? current[0]]
        } else if let plan = balancerPlan, plan.inTrackCornerClose {
            if settings.splitCornerCloseAction == .restoreSplit, let learned {
                goals = learned
                usedLearned = true
            } else {
                goals = plan.frames
            }
        } else if let learned {
            goals = learned
            usedLearned = true
        } else if protected.isEmpty, allFullCross, let restored = preferredFrames(left, previousFrames: previousFrames) {
            preferred = restored
            goals = restored
        } else if protected.isEmpty, let plan = balancerPlan, !allFullCross {
            // 2D / mixed / stranded half-height close: unify through SplitBalancer so zero empty corners survive.
            goals = plan.frames
        } else {
            if let filled = SplitFill.frames(filling: closed.map(\.frame), frames: current + protected.map(\.frame),
                                             gap: display.profile.gap, requireAll: protected.isEmpty),
               !protected.isEmpty || !filled.indices.contains(where: { first in
                   filled.indices.dropFirst(first + 1).contains { overlapsWindow(filled[first], filled[$0]) }
               }) {
                goals = Array(filled.prefix(left.count))
            } else if protected.isEmpty {
                // A local fill can be blocked by an overlap. Keep the same sizing policy when rebuilding a grid
                // or a configured group. An existing row with no group customisation can retain its learned widths.
                guard read.skipped == 0 else { return .notYet }
                let portrait = display.range.isPortrait
                left = onScreenOrder(left, portrait: portrait)
                let frames = left.map(\.frame)
                let original = group.map(\.frame)
                let baseline = original.first ?? .zero
                let crossesBands = original.contains { frame in
                    if portrait { return abs(frame.minX - baseline.minX) > 2 || abs(frame.maxX - baseline.maxX) > 2 }
                    return abs(frame.minY - baseline.minY) > 2 || abs(frame.maxY - baseline.maxY) > 2
                }
                if crossesBands || display.profile.groupLayout != nil {
                    guard let plan = GroupTiling.plan(for: frames, display: display) else { return .notYet }
                    goals = plan.frames
                    rebuiltGrid = plan.isGrid
                } else {
                    let even = GridGeometry.tiles(left.count, display: display)
                    let seeds = SplitFill.startingFrames(frames, in: even, portrait: portrait)
                    preferred = preferredFrames(Array(zip(left.map(\.window), seeds)), previousFrames: even)
                    goals = preferred ?? even
                }
                lifecycleLog.notice("Window recovery rebuilding managed tiles: no neighbour could fill the vacancy")
            }
        }
        left = Self.placing(left, as: live)
        guard !unreadWindowMayHoldSpace(read.unread, frames: goals, origin: origin) else { return .notYet }
        let moves = left.indices.filter { !CommandExecutor.sameFrame(left[$0].frame, goals[$0]) }
        // A minimised window waits to be tiled back in beside the windows left (a closed one can't be watched, so
        // `add` skips it). Taken from what left, not from the event, so one minimised while the watch was down counts.
        if settings.minimiseFillsGap {
            for entry in closed where miniRefs.contains(entry.window) {
                trackMinimised(entry.window, others: left.map(\.window), displayKey: displayKey)
            }
        }
        revision = workspaceStore[origin]?.revision
        if usedLearned { used = [SplitKey(left, on: display)] }
        usedSplits(used)
        if moves.isEmpty {
            workspaceStore.consumeReserved(closed.map(\.window), at: origin)
            recoveredWorkspace(left, displayKey: displayKey)
            if left.count > 1 { watch(left, display: display) } else {
                watchers[displayKey]?.stop()
                if solo { observeSolo(left, on: display, ticket: ticket) }
            }
            for entry in closed where !miniRefs.contains(entry.window) {
                if let bundle = entry.window.bundleID { closedOutOf[bundle, default: [:]][displayKey] = left.map(\.window) }
            }
            return .skipped
        }

        workspaceStore[origin]?.survivors = nil
        // The whole group, so a window beside one that lands short of its goal (a fixed-size app) can follow it.
        let (landed, undoMarker) = await moveFill(left, origin: origin) {
            await WindowMutationScope.$handPause.withValue(handPause(on: displayKey, ticket: ticket)) {
                await windows.moveTogetherDetailed(
                    left.indices.map { (window: left[$0].window, goal: goals[$0]) }, primaryHeight: ticket.topology.primaryHeight,
                    duration: model.glideSeconds, gap: rebuiltGrid ? nil : display.profile.gap,
                    undoingIfRefused: rebuiltGrid ? left.map(\.frame) : nil,
                    expectedFrames: left.map(\.frame), requiringExactLandings: rebuiltGrid)
            }
        }

        guard windows.mutationContext.isCurrent(ticket, on: [displayKey], refreshSpaces: true), !Task.isCancelled,
              layoutSettingsMatch(settings, on: displayKey), workspaceStore[origin]?.revision == revision else { return .skipped }
        var finals = left
        for (index, frame) in landed.enumerated() { if let frame { finals[index].frame = frame } }
        let grew = moves.filter { landed[$0] != nil }.map { HelpEvent.appName(left[$0].window) }
        guard !Task.isCancelled else { return .skipped }
        // A confirmed landing can be smaller than requested (for example, terminal row rounding).
        // A lone window has no seam to repair. Keep its real frame for learning and Undo.
        let unfitted = WindowService.unfittedIndices(goals: goals, landed: landed, exact: rebuiltGrid)
        let soloLanded = solo && landed[0] != nil
        let incomplete = !unfitted.isEmpty && !soloLanded
        if incomplete {
            workspaceStore.remember(finals, at: origin, topology: ticket.topology, baselineAt: .now)
            workspaceStore[origin]?.recoveryPending = true
            workspaceStore[origin]?.survivors = (finals, ticket.topology)
            lifecycleLog.notice("Window recovery incomplete: a window refused or the remaining tiles did not fit")
        } else {
            workspaceStore.consumeReserved(closed.map(\.window), at: origin)
            recoveredWorkspace(finals, displayKey: displayKey)
        }
        if finals.count > 1 { watch(finals, display: display) } else {
            watchers[displayKey]?.stop()
            if solo, !incomplete {
                observeSolo(finals, on: display, ticket: ticket)
                if let undoMarker {
                    lastSoloMove = SoloMove(window: finals[0].window, frame: finals[0].frame,
                                            marker: undoMarker, display: displayKey, ticket: ticket)
                }
            }
        }
        if !minimised {
            for case let bundleID? in closed.filter({ !miniRefs.contains($0.window) }).map(\.window.bundleID) {
                closedOutOf[bundleID, default: [:]][displayKey] = left.map(\.window)
            }
        }
        let affected = Set(moves).union(unfitted).sorted()
        let isLine = SplitLinePlacement(goals: goals) != nil
        let stuck = affected.filter { index in
            guard let actual = landed[index] else { return true }
            return unfitted.contains(index) || (!isLine && !CommandExecutor.sameFrame(actual, goals[index]))
        }
        let kind: HelpEventKind = if let soloPolicy, stuck.isEmpty, let entry = finals.first {
            .lastWindow(app: HelpEvent.appName(entry.window),
                        personalised: entry.window.bundleID.map { soloPolicy.apps[$0] != nil } ?? false)
        } else if stuck.isEmpty {
            .gapFilled(closed: closed.map { HelpEvent.appName($0.window) }, filled: grew,
                       usedSplit: usedLearned || preferred != nil, minimised: minimised)
        } else {
            .tilePartial(moved: affected.count - stuck.count, total: affected.count, stuck: stuck.map { HelpEvent.appName(left[$0].window) })
        }
        let split = !usedLearned ? nil : SplitMemory.lookup(SplitKey(left, on: display), in: settings.learnedSplits)
        onHelpEvent?(.make(kind: kind, source: .hand, display: display,
                           group: onScreenOrder(finals, portrait: display.range.isPortrait), split: split,
                           previous: nil, undoMarker: undoMarker))
        if incomplete { return .partial(finals) }
        return stuck.isEmpty ? .moved(finals) : .constrained(finals)
    }
}
