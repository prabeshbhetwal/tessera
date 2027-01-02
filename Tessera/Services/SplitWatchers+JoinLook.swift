import AppKit
import TesseraCore

/// One look of `joinSoon` at every display, and the move it leads to. Kept apart from `SplitWatchers+Join.swift` for
/// its line limit.
extension SplitWatchers {
    /// `.tiled` once a group was tiled, or the setting went off. `holds` leaves a window whose group has no learned split
    /// untiled and answers `.held` with it (see `splitNewWindowWait`); a hold anywhere wins, so it is looked at again.
    /// `waiting` (after the wait) tiles only where a window that waited (`now`) is still open, and leaves out any window
    /// the app opened since (not in `allowed`), answering `.held` with those so they wait their own turn. The string
    /// says why nothing was tiled, for the decision log.
    func join(_ request: JoinRequest) async -> (JoinLook, String) {
        var request = request
        let settings = model.settings, pid = request.pid
        guard settings.learnSplits, settings.splitTilesNewWindow || request.restoringMinimised else { return (.stopped, "settingOff") }
        guard !model.isTilingPaused else { return (.stopped, Self.paused) }
        guard Permissions.isAccessibilityTrusted else { return (.stopped, "noAccessibility") }
        guard ownMoves == 0 else { return (.notFound, "tesseraMoving") }
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        let startsHere = request.startsGroups && settings.splitNewWindowScope != .tiledDisplays
        var done = false, held: [WindowRef] = [], reason = "noWindowYet", settleOnly = true
        var stoppedReason: String?
        for display in displays.displays {
            let key = display.id.storageKey
            if let only = request.displaysOnly, !only.contains(key) { continue }
            // The event's own Space: a look never follows the user to another one.
            guard ticket.topology.contains(display), windows.mutationContext.isCurrent(ticket, on: [key], refreshSpaces: true),
                  request.origin.workspaces[key] == ticket.workspaces[key],
                  request.origin.workspaceVersions[key, default: 0] == ticket.workspaceVersions[key, default: 0]
            else { reason = "spaceChanged"; continue }
            // A Tile, a placement or a hand change since the event is the newer word on this display.
            guard request.origin.layoutEpochs[key, default: 0] == ticket.layoutEpochs[key, default: 0] else {
                reason = "newerLayout"; continue
            }
            // A recovery moves this display's own windows: joining now would have both move them.
            guard pendingFills[key] == nil, pendingResumes[key] == nil else { reason = "recoveryRunning"; continue }
            let group = request.groups[key] ?? []
            let restoreSingle = request.startsGroups && settings.soloLayout(on: display)?.restoreOnOpen == true
            guard !group.isEmpty || startsHere || restoreSingle else { continue }
            // With no group here the newcomer often opens over the only other window: keep covered windows in the read.
            // Zoom-button filtering runs off `@MainActor` inside `visibleWindowsCounted` (`requireZoomable: true`).
            let read = await windows.visibleWindowsCounted(
                on: display.frame, primaryHeight: ticket.topology.primaryHeight, excluding: settings.tilingExcludedBundleIDs,
                retaining: group, includingNewWindowsOf: pid, existingWindowIDs: request.existing(on: key),
                admittedNewcomerIDs: request.admittedNewcomers, keepingCoveredByNewcomer: group.isEmpty, patient: true, requireZoomable: true)
            guard !Task.isCancelled, ownMoves == 0 else { return (.notFound, "tesseraMoving") }
            guard windows.mutationContext.isCurrent(ticket, on: [key], refreshSpaces: true),
                  displays.displays.contains(display) else { reason = "spaceChanged"; continue }
            guard pendingFills[key] == nil, pendingResumes[key] == nil else { reason = "recoveryRunning"; continue }
            // An app on this display that did not answer in time has windows this look cannot see: decide on a full
            // list. The last retry goes ahead with what it has rather than leave the window untiled for a hung app.
            guard read.skipped == 0 || request.lastAttempt else { reason = "appNotAnswering"; continue }
            // A group starts on a partial read only where no unread app's window lies over the windows to be tiled.
            if read.skipped > 0, group.isEmpty, read.found.contains(where: { entry in read.unread.contains { $0.intersects(entry.frame) } }) {
                reason = "appNotAnswering"; continue
            }
            for (id, keys) in supersededNewWindows[pid] ?? [:] {
                request.supersededNewcomers[id, default: []].formUnion(keys)
            }
            var found = read.found
            let known = request.known[key] ?? []
            var joined = found.filter { $0.window.pid == pid && !known.contains($0.window)
                && request.admits($0.window.windowID, on: key) }
            // A window still awaiting an AX ID (or belonging to an older event) cannot be moved as
            // a peer when an explicit creation starts a new group.
            if group.isEmpty, found.contains(where: { entry in
                guard entry.window.pid == pid else { return false }
                guard let id = entry.window.windowID else { return request.admittedNewcomers != nil }
                if request.supersededNewcomers[id]?.contains(key) == true { return true }
                return request.admittedNewcomers != nil && !request.admits(id, on: key)
            }) {
                reason = "unrelatedForegroundWindow"
                continue
            }
            if let waiting = request.waiting, !joined.isEmpty {
                let newcomers = joined.map(\.window).filter { !waiting.allowed.contains($0) }
                held += newcomers
                guard joined.contains(where: { waiting.now.contains($0.window) }) else { continue }
                found.removeAll { newcomers.contains($0.window) }
                joined.removeAll { newcomers.contains($0.window) }
            }
            if restoreSingle, read.skipped == 0, read.found.count == 1, joined.count == 1,
               let entry = joined.first, group.isEmpty || request.restored {
                if request.settles {
                    observeSolo(joined, on: display, ticket: ticket)
                    held.append(entry.window)
                } else if await restoreSolo(entry.window, on: display, ticket: ticket) {
                    done = true
                } else if mouseDown() {
                    reason = Self.mouseHeld
                } else {
                    stoppedReason = "soloChanged"
                }
                continue
            }
            let members = group.filter { window in !joined.contains { $0.window == window } }
            if !members.isEmpty, !joined.isEmpty {
                let cohort = members + joined.map(\.window)
                guard let scoped = Self.managedJoinWindows(in: found, cohort: cohort) else {
                    reason = "unrelatedForegroundWindow"
                    continue
                }
                found = scoped
            }
            let present = members.filter { window in found.contains { $0.window == window } }
            let ordered = onScreenOrder(found, portrait: display.range.isPortrait)
            let learned = settings.learnedFrames(for: ordered, display: display).flatMap { frames in
                GroupTiling.acceptsLearnedFrames(frames, on: display) ? frames : nil
            }
            let capacity = GroupTiling.capacity(on: display)
            let facts = JoinFacts(
                scope: settings.splitNewWindowScope, startsGroups: request.startsGroups, watched: members.count,
                present: present.count, found: found.count, joined: joined.count,
                apps: Set(found.map { $0.window.bundleID ?? "pid \($0.window.pid)" }).count, maxColumns: capacity,
                freshApp: request.freshApp, restored: request.restored, hasLearnedSplit: learned != nil, holds: request.holds)
            switch JoinDecision.decide(facts) {
            case .skip(let why): reason = why.rawValue
            case .hold: held += joined.map(\.window); settleOnly = false
            // A first sighting on a display with no group waits a moment: a splash or sign-in window is gone by then.
            case .tile where members.isEmpty && request.settles: held += joined.map(\.window)
            case .tile:
                // If 2 existing windows hold an open corner (e.g., after a 2-window corner snap), drop a 3rd newcomer
                // directly into that open corner instead of reshuffling the whole screen.
                var cornerGoals: [CGRect]?
                if learned == nil, members.count == 2, joined.count == 1 {
                    let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
                    let existingFrames = ordered.filter { entry in !joined.contains { $0.window == entry.window } }.map(\.frame)
                    let limits = GroupTiling.limits(on: display)
                    let preference = display.profile.groupLayout?.preference ?? .automatic
                    if preference != .sideBySide, limits.effectiveRows >= 2, limits.effectiveColumns >= 2,
                       let slot = SplitBalancer.openCornerSlot(in: existingFrames, usable: usable,
                                                              gap: display.profile.gap, portrait: display.range.isPortrait),
                       GroupTiling.preservesMinimumTileSize(existingFrames + [slot], on: display) {
                        cornerGoals = ordered.map { entry in
                            joined.contains { $0.window == entry.window } ? slot : entry.frame
                        }
                    }
                }
                let plan = (learned == nil && cornerGoals == nil)
                    ? GroupTiling.plan(for: ordered.map(\.frame), display: display) : nil
                switch await tileIn(ordered, learned: learned ?? cornerGoals, plan: plan, joined: joined,
                                    display: display, restored: request.restored, settings: settings,
                                    usedLearnedSplit: learned != nil, usesOpenCorner: cornerGoals != nil, unread: read.unread) {
                case .tiled: done = true
                case .unfitted: stoppedReason = "wontFit"
                case .handMoved: stoppedReason = "handChange"
                case .retryable(let why): reason = why
                }
            }
        }
        if !held.isEmpty { return (.held(held), settleOnly ? "settle" : "wait") }
        if done { return (.tiled, "tiled") }
        if let stoppedReason { return (.stopped, stoppedReason) }
        return (.notFound, reason)
    }

    /// A managed join is for its existing members and the new windows that triggered it. An outsider may be
    /// present under them, but an exposed window in front or clear of those tiles keeps its space.
    static func managedJoinWindows(in windows: ManagedWindowGroup, cohort: [WindowRef]) -> ManagedWindowGroup? {
        let members = windows.indices.filter { cohort.contains(windows[$0].window) }
        for index in windows.indices where !cohort.contains(windows[index].window) {
            let overlaps = members.filter { overlapsWindow(windows[$0].frame, windows[index].frame) }
            guard !overlaps.isEmpty, overlaps.allSatisfy({ $0 < index }) else { return nil }
        }
        return members.map { windows[$0] }
    }

    private enum TileInOutcome { case tiled, unfitted, handMoved, retryable(String) }

    private func tileIn(_ ordered: ManagedWindowGroup, learned: [CGRect]?, plan: GroupTilingPlan?,
                        joined: ManagedWindowGroup, display: DisplayContext,
                        restored: Bool, settings: TesseraSettings, usedLearnedSplit: Bool = false,
                        usesOpenCorner: Bool = false, unread: [CGRect] = []) async -> TileInOutcome {
        // Nothing below suspends before the move begins.
        guard !model.isTilingPaused else { return .retryable(Self.paused) }
        guard !mouseDown() else { return .retryable(Self.mouseHeld) }
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        guard windows.mutationContext.isCurrent(ticket, on: [display.id.storageKey], refreshSpaces: true),
              ticket.topology.contains(display), displays.displays.contains(display) else { return .retryable("spaceChanged") }
        let key = display.id.storageKey
        let origin = workspaceKey(key, ticket: ticket)
        let record = workspaceStore[origin]
        let revision = record?.revision
        let reopened = record?.reopenedReservations(for: joined, into: ticket.topology) ?? []
        let opening = ordered.map(\.window) + reopened.map(\.previous)
        let reserved = record.map { value in
            value.project(value.reserved.filter { !opening.contains($0.window) }, into: ticket.topology).map(\.frame)
        } ?? []
        let hasReservations = !reopened.isEmpty || !reserved.isEmpty
        let newcomers = Set(ordered.indices.filter { index in joined.contains { $0.window == ordered[index].window } })
        let unmatchedNewcomers = newcomers.filter { index in !reopened.contains { $0.window == ordered[index].window } }
        // Whole-display plans assume every slot is available. Share an occupied
        // stretch beside a reservation when the proposed layout would cover it.
        let proposed = learned ?? plan?.frames
        let sharesTiles = reopened.isEmpty && !reserved.isEmpty && !GroupTiling.keepsClear(proposed ?? [], of: reserved)
        let usedSplit = usedLearnedSplit && reopened.isEmpty && !sharesTiles
        let planned = reopened.isEmpty && !sharesTiles ? plan : nil
        let groupGrid = planned.flatMap { $0.isGrid
            ? HelpEvent.GroupGrid(columns: $0.columns, rows: $0.rows, usesFullHeightSide: $0.usesFullHeightSide) : nil }
        let goals: [CGRect]
        var redistributed: [Int] = []
        if sharesTiles {
            guard let shared = GroupTiling.sharingPlan(ordered.map(\.frame), newcomers: newcomers,
                                                       reserved: reserved, on: display,
                                                       allowPerpendicular: settings.splitJoinOverflowAction == .arrangeInGrid)
            else { return .unfitted }
            (goals, redistributed) = shared
        } else if reopened.isEmpty {
            guard let proposed else { return .retryable(JoinSkip.tooMany.rawValue) }
            goals = proposed
        } else if unmatchedNewcomers.isEmpty {
            goals = ordered.map { entry in
                reopened.first(where: { $0.window == entry.window })?.frame ?? entry.frame
            }
        } else {
            let placed = ordered.map { entry in
                reopened.first(where: { $0.window == entry.window })?.frame ?? entry.frame
            }
            if !reserved.isEmpty {
                guard let shared = GroupTiling.sharingPlan(placed, newcomers: unmatchedNewcomers,
                                                           reserved: reserved, on: display,
                                                           allowPerpendicular: settings.splitJoinOverflowAction == .arrangeInGrid)
                else { return .unfitted }
                (goals, redistributed) = shared
            } else if let proposed {
                goals = proposed
            } else {
                return .retryable(JoinSkip.tooMany.rawValue)
            }
        }
        // The last attempt goes ahead without an app that hangs, but covers no more of its windows than the group already
        // does. The gaps between the tiles count as covered.
        let seam = -display.profile.gap / 2
        let present = ordered.filter { entry in !joined.contains { $0.window == entry.window } }.map { $0.frame.insetBy(dx: seam, dy: seam) }
        guard !unread.contains(where: { silent in
            goals.contains { WindowVisibility.exposedIndices(present + [$0.intersection(silent)]).contains(present.count) }
        }) else { return .retryable("appNotAnswering") }
        if hasReservations {
            let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile).insetBy(dx: -2, dy: -2)
            guard GroupTiling.keepsClear(goals, of: reserved), goals.indices.allSatisfy({ i in
                usable.contains(goals[i])
                    && !goals.dropFirst(i + 1).contains { overlapsWindow($0, goals[i]) }
            }) else { return .retryable("moveRefused") }
        }
        let moves = ordered.indices.filter { !CommandExecutor.sameFrame(ordered[$0].frame, goals[$0]) }
        let newMembers = joined.map(\.window)
        // Already in its place (an app reopening a window where it was last tiled): nothing moves, so no move's end
        // re-arms the watchers. Re-arm here, or the group is watched without it and its close leaves a gap.
        guard !moves.isEmpty else {
            guard publishJoinedGroup(ordered, joined: newMembers, replacing: reopened,
                                     display: display, ticket: ticket, revision: revision)
            else { return .retryable("moveRefused") }
            if usedSplit { self.usedSplit(SplitKey(ordered, on: display)) }
            armSoon(after: .zero)
            return .tiled
        }

        let before = snapshotWorkspace(key, ticket: ticket)
        beginOwnMove()
        defer { endOwnMove() }
        // Row groups can follow the real edge of a window that lands short. Compact and reserved slots need an exact fit.
        // A window still loading can refuse its first move: it is asked again in the same undo step rather than left
        // floating over the group that just made room for it.
        let exact = hasReservations || groupGrid != nil || usesOpenCorner
        let fallbackPlan = !usedSplit && !hasReservations && planned?.isGrid == false
            && settings.splitJoinOverflowAction == .arrangeInGrid
            ? GroupTiling.gridPlan(for: ordered.map(\.frame), display: display) : nil
        let pause = handPause(on: key, ticket: ticket)
        let minimum = GroupTiling.minimumTileSize(on: display)
        let floors = Dictionary(uniqueKeysWithValues: redistributed.map { ($0, minimum) })
        let checkAll = floors.isEmpty && (planned != nil || usesOpenCorner)
        let result = await WindowMutationScope.$handPause.withValue(pause) { await windows.moveTogetherDetailed(
            ordered.indices.map { (window: ordered[$0].window, goal: goals[$0]) },
            primaryHeight: ticket.topology.primaryHeight, duration: model.glideSeconds,
            rollbackDuration: model.rollbackSeconds, gap: exact ? nil : display.profile.gap,
            minimumTileSize: checkAll ? minimum : nil,
            retrying: newcomers, undoingIfRefused: ordered.map(\.frame), requiringExactLandings: exact,
            fallbackGoals: fallbackPlan?.frames, minimumTileSizes: floors, reserved: reserved,
            publish: { [weak self] verified, commit in
                commit.publish { claim in
                    guard let self, self.layoutSettingsMatch(settings, on: key),
                          !ordered.contains(where: { entry in
                              guard let id = entry.window.windowID else { return false }
                              return self.supersededNewWindows[entry.window.pid]?[id]?.contains(key) == true
                          }),
                          !usedSplit || GroupTiling.acceptsLearnedFrames(verified, on: display),
                          !checkAll || GroupTiling.preservesMinimumTileSize(verified, on: display),
                          floors.isEmpty || GroupTiling.preservesMinimumTileSize(floors.keys.map { verified[$0] }, on: display)
                    else { return false }
                    let finals = zip(ordered, verified).map { ($0.window, $1) }
                    return self.publishJoinedGroup(finals, joined: newMembers, replacing: reopened,
                                                   display: display, ticket: ticket, revision: revision, claim: claim)
                }
            }) }
        // Undo can take the move back while the joined group is being published, or before its step could hold the change.
        let change = change(since: before, members: ordered.map(\.window))
        var undone = result.undone
        if let batch = result.batch, result.outcome == .landed {
            undone = await !windows.attach(UndoStepChanges(workspaces: [change]), toBatch: batch)
        }
        if undone {
            putBack(change)
            return .retryable("moveRefused")
        }
        guard !Task.isCancelled, windows.mutationContext.isCurrent(ticket, on: [display.id.storageKey], refreshSpaces: true),
              displays.displays.contains(display), layoutSettingsMatch(settings, on: display.id.storageKey)
        else { return .retryable("spaceChanged") }

        // A failed join rolls back as a group. Arm close recovery only from frames the windows actually accepted.
        let finals: ManagedWindowGroup = zip(ordered, result.landed).compactMap { entry, frame in
            frame.map { (entry.window, $0) }
        }
        guard finals.count == ordered.count else {
            if pause.handMoved || pause.gaveUp { await settleGroup(before: ordered, on: display.id.storageKey, ticket: ticket) }
            if pause.handMoved { return .handMoved }
            if pause.gaveUp { return .retryable(Self.mouseHeld) }
            return result.outcome == .unfitted ? .unfitted : .retryable("moveRefused")
        }
        noteAutoMoved(finals)
        let landedGrid = result.usedFallback
            ? fallbackPlan.map { HelpEvent.GroupGrid(columns: $0.columns, rows: $0.rows, usesFullHeightSide: $0.usesFullHeightSide) }
            : groupGrid
        let kind = HelpEventKind.windowJoined(joined: joined.map { HelpEvent.appName($0.window) },
                                              usedSplit: usedSplit, restored: restored)
        if usedSplit { self.usedSplit(SplitKey(ordered, on: display)) }
        let split = usedSplit ? SplitMemory.lookup(SplitKey(ordered, on: display), in: settings.learnedSplits) : nil
        if let undoMarker = result.undoMarker {
            let joinedBundles = Set(joined.compactMap(\.window.bundleID))
            if joinedBundles.count == 1, let bundleID = joinedBundles.first, let first = joined.first?.window {
                onAutoTiled?(bundleID, HelpEvent.appName(first), undoMarker)
            }
        }
        onHelpEvent?(.make(kind: kind, source: .hand, display: display,
                           group: onScreenOrder(finals, portrait: display.range.isPortrait), split: split,
                           previous: nil, undoMarker: result.undoMarker, groupGrid: landedGrid))
        return .tiled
    }
}
