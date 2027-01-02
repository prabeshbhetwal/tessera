import AppKit
import TesseraCore

/// Two tiled windows trading places after one is dropped on the other.
extension CommandExecutor {
    /// The tiled group `window` is in, itself first, and what the pointer can be over. Nil when it is in none, or the
    /// group no longer stands where it was tiled. Works while automatic tiling is off or paused: the person asked.
    func swapGroup(for window: WindowRef, dragged: DraggedWindow, ticket: WindowMutationContext.Ticket) async
        -> (members: ManagedWindowGroup, board: SwapBoard, reserved: [CGRect])? {
        let excluded = model.settings.tilingExcludedBundleIDs, before = dragged.frame
        guard model.settings.dragSwapsWindows, !(window.bundleID.map(excluded.contains) ?? false),
              let display = displays.displays.display(at: CGPoint(x: before.midX, y: before.midY)), ticket.topology.contains(display) else { return nil }
        let key = display.id.storageKey, usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
        var group: ManagedWindowGroup
        if let cohort = splitWatcher.activeManagedCohort(on: key, ticket: ticket) { group = cohort }
        else {
            // Nothing is watched here: windows that fill the display side by side are a group all the same.
            let read = await windows.visibleWindowsCounted(on: display.frame, primaryHeight: ticket.topology.primaryHeight,
                                                           excluding: excluded, ignoringOcclusionOf: window, forPreview: true)
            guard read.skipped == 0 else { return nil }
            group = [(window, before)] + read.found.filter { $0.window != window }
        }
        guard let own = group.first(where: { $0.window == window }), Self.stands(before, at: own.frame) else { return nil }
        // Where the others really are, from the list the drag began with.
        var members = [own]
        for member in group where member.window != window {
            guard let seen = dragged.others.first(where: { $0.id == member.window.windowID }), Self.stands(seen.frame, at: member.frame) else { return nil }
            members.append((member.window, seen.frame))
        }
        guard members.count > 1, case let .success(slots) = SplitLearner.learn(members.map { ($0.window.bundleID, $0.frame) },
                                                                              usable: usable, gap: display.profile.gap) else { return nil }
        let saved = SplitMemory.lookup(SplitKey(members, on: display), in: model.settings.learnedSplits)?
            .following(gap: display.profile.gap, usable: usable)
        let record = splitWatcher.workspaceStore[splitWatcher.workspaceKey(key, ticket: ticket)]
        let reserved = record.map { $0.project($0.reserved, into: ticket.topology).map(\.frame) } ?? []
        guard let board = SwapBoard(
            slots: members.map(\.frame),
            sightings: dragged.others.map { seen in
                .init(frame: seen.frame, slot: members.dropFirst().firstIndex { $0.window.windowID == seen.id })
            },
            reserved: reserved,
            isSaved: saved?.matches(slots, usable: usable, tolerance: SwapBoard.tolerance) == true,
            usable: usable, gap: display.profile.gap) else { return nil }
        return (members, board, reserved)
    }

    private static func stands(_ frame: CGRect, at slot: CGRect) -> Bool {
        let near = SwapBoard.tolerance
        return abs(frame.minX - slot.minX) <= near && abs(frame.maxX - slot.maxX) <= near
            && abs(frame.minY - slot.minY) <= near && abs(frame.maxY - slot.maxY) <= near
    }

    /// Both windows land in each other's places, with the group refitted around one that won't take the other's size, or
    /// both go back to where they were before the drag. Run by `finish(_:)`.
    func swap(_ drop: WindowDrop, with slot: Int, on display: DisplayContext, now: CGRect, pause: HandPause) async -> CommandResult {
        let plan = drop.plan, began = Date(), key = display.id.storageKey, members = plan.members
        guard let board = plan.board, members.indices.contains(slot), slot > 0 else { return Failure.overtaken.result }
        let names = (app: HelpEvent.appName(plan.window), other: HelpEvent.appName(members[slot].window))
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        let goals = board.trading(with: slot), standing = [now] + board.slots.dropFirst()
        // Where everything goes back to: the dragged window to where it was picked up, not to its slot.
        let origin = [plan.before] + board.slots.dropFirst()
        /// Where each window stands against `slots`, as far as its app says.
        func positions(of windows: [WindowRef], against slots: [CGRect]) async -> [(name: String, position: SwapPosition)] {
            var found: [(name: String, position: SwapPosition)] = []
            for (window, slot) in zip(windows, slots) {
                let position: SwapPosition = if let frame = await self.windows.frame(of: window) { WindowService.near(frame, slot) ? .back : .elsewhere } else { .unknown }
                found.append((HelpEvent.appName(window), position))
            }
            return found
        }
        func failed(_ failure: Failure) -> CommandResult {
            reportStop(.swap(app: names.app, other: names.other), failure.stopReason, on: display, began: began, source: .hand)
            return failure.result
        }
        /// Something stood in the way before anything moved: only the dragged window is out of place.
        func refuse(_ reason: String) async -> CommandResult {
            guard isOn(drop) else { return Failure.overtaken.result }
            guard !pause.handMoved, !pause.gaveUp else { return failed(.overtaken) }
            _ = await windows.apply(origin[0], to: plan.window, primaryHeight: ticket.topology.primaryHeight,
                                    crossingDisplays: false, duration: model.rollbackSeconds, expectedFrame: now)
            let there = await positions(of: [plan.window], against: [origin[0]])
            return failed(Failure(message: SwapReport.message(names.app, names.other, reason: reason, windows: there)))
        }

        if let cohort = splitWatcher.activeManagedCohort(on: key, ticket: ticket),
           cohort.count != members.count || !cohort.allSatisfy({ entry in members.contains { $0.window == entry.window } }) {
            return await refuse("their group changed")
        }
        guard await windows.canBeginGroupMove(Array(zip(members.map(\.window), standing))) else { return await refuse("a window beside them moved") }
        // Something may have come over the other tile, or opened there, since it was lit.
        switch await windows.cover(of: members[slot].window, at: drop.point, ignoring: plan.window, primaryHeight: ticket.topology.primaryHeight) {
        case .clear: break
        case .covered: return await refuse("another window is over \(names.other)")
        case .gone: return await refuse("the windows there changed")
        }
        // Nothing is awaited between here and the claim.
        guard isOn(drop) else { return Failure.overtaken.result }
        let before = splitWatcher.snapshotWorkspace(key, ticket: ticket)
        guard let next = windows.mutationContext.overridingLayouts(ticket, on: [key]) else {
            return failed(failure(ticket, on: display, reason: WindowService.changedMessage))
        }
        splitWatcher.explicitLayout(on: [key], ticket: next)
        return await WindowMutationScope.$ticket.withValue(next) {
            let result = await windows.moveTogetherDetailed(
                zip(members, goals).map { (window: $0.window, goal: $1) }, primaryHeight: next.topology.primaryHeight,
                duration: model.glideSeconds, rollbackDuration: model.rollbackSeconds, gap: display.profile.gap,
                minimumTileSize: board.minimumTileSize(GroupTiling.minimumTileSize(on: display)),
                undoingIfRefused: origin, expectedFrames: Array(standing), reserved: plan.reserved)
            switch result.outcome {
            case .landed: break
            case .cancelled:
                if pause.isCalledOff { splitWatcher.resumeInterrupted([before], ticket: next) }
                return result.undone || !isOn(drop) ? Failure.overtaken.result : failed(.overtaken)
            case .preflightRefused:
                splitWatcher.resumeInterrupted([before], ticket: next)
                return await refuse("a window beside them moved")
            case .unfitted, .refused:
                splitWatcher.resumeInterrupted([before], ticket: next)
                let reason = result.outcome == .unfitted ? "they don’t fit in each other’s places" : "one of them didn’t accept its new place"
                let there = await positions(of: members.map(\.window), against: origin)
                // A changed Space or display keeps its own reason, and nothing is moved after it.
                if windows.mutationContext.isOvertaken(next, on: [key]) { return failed(.overtaken) }
                let cause = windows.mutationContext.isCurrent(next, on: [key], refreshSpaces: true) ? reason : "the display or Space changed"
                return failed(Failure(message: SwapReport.message(names.app, names.other, reason: cause, windows: there)))
            }
            let finals = Self.landed(members, at: result.landed[...])
            var changes = UndoStepChanges()
            if model.settings.learnSplits, splitWatcher.watch(finals, display: display) {
                changes.workspaces.append(splitWatcher.change(since: before, members: finals.map(\.window)))
                changes.split = display.id.hasTransientStorageKey ? nil : learnArrangement(finals, on: display, coveringDisplay: false)
            }
            if let batch = result.batch, await !windows.attach(changes, toBatch: batch) {
                takeBack(changes)
                return Failure.overtaken.result
            }
            let adjusted = !zip(finals, goals).allSatisfy { WindowService.near($0.frame, $1) }
            onEvent?(.make(kind: .swapped(app: names.app, other: names.other, adjusted: adjusted), source: .hand, display: display,
                           group: onScreenOrder(finals, portrait: display.range.isPortrait), split: nil, previous: nil,
                           undoMarker: result.undoMarker))
            return .success
        }
    }
}
