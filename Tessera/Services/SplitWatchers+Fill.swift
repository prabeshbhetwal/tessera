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
        let merged = prepareRecovery(group, at: origin, topology: sourceTopology, baselineAt: baselineAt,
                                     minimised: minimised, retrying: expectedRevision != nil)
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
                    if !Task.isCancelled, outcome != "recovered", self?.workspaceStore[origin]?.recoveryPending == true {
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
                var previouslyAbsent = Set<CGWindowID>()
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
                    switch await self.fill(group, displayKey: displayKey, minimised: minimised, baselineAt: baselineAt,
                                           previouslyAbsent: &previouslyAbsent) {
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
    private func fill(_ initialGroup: ManagedWindowGroup, displayKey: String, minimised: Bool, baselineAt: ContinuousClock.Instant,
                      previouslyAbsent: inout Set<CGWindowID>) async
        -> FillOutcome {
        let settings = model.settings
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        let origin = workspaceKey(displayKey, ticket: ticket)
        let record = workspaceStore[origin]
        var revision = record?.revision
        let reserved = record.map { $0.project($0.reserved, into: ticket.topology) } ?? []
        let known = initialGroup + reserved.filter { entry in !initialGroup.contains { $0.window == entry.window } }
        guard windows.mutationContext.isCurrent(ticket, on: [displayKey], refreshSpaces: true) else { return .skipped }
        guard !model.isTilingPaused, settings.learnSplits, settings.splitFillsClosedGap, !known.isEmpty,
              let display = displays.displays.first(where: { $0.id.storageKey == displayKey }) else {
            workspaceStore[origin]?.recoveryPending = false
            return .skipped
        }
        guard ticket.topology.contains(display) else { return .notYet }
        guard ownMoves == 0 else { return .busy }
        let started = ownMoveCount
        // Front-most first, so the most recently used window comes first.
        let read = await windows.visibleWindowsCounted(on: display.frame, primaryHeight: ticket.topology.primaryHeight,
                                                      excluding: settings.tilingExcludedBundleIDs, retaining: known.map(\.window))
        let visible = read.found
        guard !Task.isCancelled, workspaceStore[origin]?.revision == revision,
              windows.mutationContext.isCurrent(ticket, on: [displayKey], refreshSpaces: true) else { return .skipped }
        guard ownMoves == 0, ownMoveCount == started else { return .busy }
        guard let group = recoveryReferences(known, visible: visible, origin: origin, topology: ticket.topology) else { return .notYet }
        let members = group.map(\.window)
        var left = visible.filter { members.contains($0.window) }
        let excluded = members.filter { settings.tilingExcludedBundleIDs.contains($0.bundleID ?? "") }
        guard excluded.isEmpty else {
            return abandonRecovery(left, leaving: excluded, on: display, origin: origin, revision: revision, because: .excluded)
        }
        let moved = survivorsMoved(left, origin: origin, topology: ticket.topology)
        guard !unreadWindowMayHoldSpace(read.unread, frames: group.map(\.frame), origin: origin) else { return .notYet }
        let absent = group.filter { entry in !left.contains { $0.window == entry.window } }
        guard let leaving = await departures(absent, previouslyAbsent: &previouslyAbsent, record: record,
                                             baselineAt: baselineAt, display: display, settings: settings, ticket: ticket)
        else { return .notYet }
        let closed = leaving.closed, protected = leaving.protected
        let miniRefs = leaving.minimised, closedRefs = leaving.closedRefs, strayed = leaving.strayed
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
        func commitProtectedAndClosed() {
            workspaceStore.reserve(protected, at: origin, closed: closedRefs)
            for ref in leaving.protectedMinis { trackMinimised(ref, others: left.map(\.window), displayKey: displayKey, rejoin: false) }
            // A closed member's window ID is new again if the app shows that same window later (Dock reopen).
            lifecycle.forget(closedRefs)
            for ref in closedRefs where !left.isEmpty {
                if let bundle = ref.bundleID { closedOutOf[bundle, default: [:]][displayKey] = left.map(\.window) }
            }
        }
        guard strayed.isEmpty else {
            // The gap is left open, but a minimised window still keeps its place.
            commitProtectedAndClosed()
            return abandonRecovery(left, leaving: strayed + closed.map(\.window), on: display, origin: origin,
                                   revision: workspaceStore[origin]?.revision, because: .changedDisplay)
        }
        guard !closed.isEmpty else {
            if !protected.isEmpty {
                commitProtectedAndClosed()
                recoveredWorkspace(left, displayKey: displayKey)
                return .skipped
            }
            return .notYet
        }
        if left.isEmpty {
            if protected.isEmpty {
                lifecycle.forget(closedRefs)
                recoveredWorkspace([], displayKey: displayKey)
                return .skipped
            }
            commitProtectedAndClosed()
            workspaceStore.remember([], at: origin, topology: ticket.topology, baselineAt: .now)
            workspaceStore[origin]?.recoveryPending = true
            return .suspended
        }
        guard !moved else {
            // The gap is left open, but a minimised window still keeps its place.
            commitProtectedAndClosed()
            return abandonRecovery(left, leaving: closed.map(\.window), on: display, origin: origin,
                                   revision: workspaceStore[origin]?.revision, because: .moved)
        }
        let live = left
        if let retry = workspaceStore[origin]?.recovery, retry.batch != nil {
            left = Self.placing(left, as: retry.frames(in: ticket.topology))
        }
        left = beforeStoppedFill(left, origin: origin)
        guard let plan = closePlan(for: left, closed: closed, protected: protected, original: group,
                                   display: display, settings: settings, completeRead: read.skipped == 0) else { return .notYet }
        let goals = plan.goals, solo = plan.soloPolicy != nil
        left = Self.placing(plan.survivors, as: live)
        guard !unreadWindowMayHoldSpace(read.unread, frames: goals, origin: origin) else { return .notYet }
        commitProtectedAndClosed()
        let moves = left.indices.filter { !CommandExecutor.sameFrame(left[$0].frame, goals[$0]) }
        // An unrelated panel over a stationary tile needn't veto a move elsewhere.
        // Include the entire path of each glide. Keep every accepted outsider fixed.
        let paths = closed.map(\.frame) + moves.map { left[$0].frame.union(goals[$0]) }
        let background = record?.recovery?.background ?? record?.backgroundWindows ?? [:]
        let blockers = blockingWindows(in: visible, group: group, departed: closed, background: background,
                                       affected: paths, reportingOn: ticket.topology.displays.first { $0.key == displayKey }?.number)
        guard blockers.isEmpty else {
            return waitForClearSpace(left, departed: closed, blockers: blockers, display: display, origin: origin,
                                     ticket: ticket, minimised: minimised)
        }
        let exact = plan.rebuiltGrid || !protected.isEmpty || visible.contains { entry in
            !members.contains(entry.window) && !paths.contains { overlapsWindow($0, entry.frame) }
        }
        // A minimised window waits to be tiled back in beside the windows left (a closed one can't be watched, so
        // `add` skips it). Taken from what left, not from the event, so one minimised while the watch was down counts.
        if settings.minimiseFillsGap {
            for entry in closed where miniRefs.contains(entry.window) {
                trackMinimised(entry.window, others: left.map(\.window), displayKey: displayKey)
            }
        }
        revision = workspaceStore[origin]?.revision
        usedSplits(plan.used)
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
        let result = await moveFill(left, origin: origin) {
            await WindowMutationScope.$handPause.withValue(handPause(on: displayKey, ticket: ticket)) {
                await windows.moveTogetherDetailed(
                    left.indices.map { (window: left[$0].window, goal: goals[$0]) }, primaryHeight: ticket.topology.primaryHeight,
                    duration: model.glideSeconds, gap: exact ? nil : display.profile.gap,
                    undoingIfRefused: exact ? left.map(\.frame) : nil,
                    expectedFrames: left.map(\.frame), requiringExactLandings: exact, reserved: protected.map(\.frame))
            }
        }

        guard windows.mutationContext.isCurrent(ticket, on: [displayKey], refreshSpaces: true), !Task.isCancelled,
              layoutSettingsMatch(settings, on: displayKey), workspaceStore[origin]?.revision == revision else { return .skipped }
        let landed = result.landed, undoMarker = result.undoMarker
        let landedGroup: ManagedWindowGroup = zip(left, landed).compactMap { entry, frame in frame.map { (entry.window, $0) } }
        if !landedGroup.isEmpty { noteAutoMoved(landedGroup) }
        var finals = left
        for (index, frame) in result.incompleteWrites { finals[index].frame = frame }
        for (index, frame) in landed.enumerated() { if let frame { finals[index].frame = frame } }
        let grew = moves.filter { landed[$0] != nil }.map { HelpEvent.appName(left[$0].window) }
        guard !Task.isCancelled else { return .skipped }
        // A confirmed landing can be smaller than requested (for example, terminal row rounding).
        // A lone window has no seam to repair. Keep its real frame for learning and Undo.
        let unfitted = WindowService.unfittedIndices(goals: goals, landed: landed, exact: exact)
        let soloLanded = solo && landed[0] != nil
        let incomplete = !unfitted.isEmpty && !soloLanded
        if incomplete {
            workspaceStore.remember(finals, at: origin, topology: ticket.topology, baselineAt: .now)
            workspaceStore[origin]?.recovery?.batch = result.batch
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
        let kind: HelpEventKind = if let soloPolicy = plan.soloPolicy, stuck.isEmpty, let entry = finals.first {
            .lastWindow(app: HelpEvent.appName(entry.window),
                        personalised: entry.window.bundleID.map { soloPolicy.apps[$0] != nil } ?? false)
        } else if stuck.isEmpty {
            .gapFilled(closed: closed.map { HelpEvent.appName($0.window) }, filled: grew,
                       usedSplit: !plan.used.isEmpty, minimised: minimised)
        } else {
            .tilePartial(moved: affected.count - stuck.count, total: affected.count, stuck: stuck.map { HelpEvent.appName(left[$0].window) })
        }
        let split = !plan.usedLearned ? nil : SplitMemory.lookup(SplitKey(left, on: display), in: settings.learnedSplits)
        onHelpEvent?(.make(kind: kind, source: .hand, display: display,
                           group: onScreenOrder(finals, portrait: display.range.isPortrait), split: split,
                           previous: nil, undoMarker: undoMarker))
        if incomplete { return .partial(finals) }
        return stuck.isEmpty ? .moved(finals) : .constrained(finals)
    }
}
