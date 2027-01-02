import AppKit
import TesseraCore

/// What Tessera worked out about a window as the person began to drag it.
struct DragPlan {
    let window: WindowRef
    /// Where the window stood as the button went down. A nudge may have left it a little off its slot on the `board`.
    let before: CGRect
    let ticket: WindowMutationContext.Ticket
    /// The tiled group the window is in, itself first, in the order of `board`'s slots. Empty when it is in none.
    var members: ManagedWindowGroup = []
    var board: SwapBoard?
    /// Reserved slots on the group's display so constrained swaps never expand followers into a reserved space.
    var reserved: [CGRect] = []
    /// The windows an edge snap would move, for the preview.
    var surroundings: SnapSurroundings
}

/// A window let go where Tessera promised to do something with it.
struct WindowDrop {
    let token = UUID().uuidString
    let plan: DragPlan
    let goal: WindowDragTracker.Goal
    /// Where the pointer was as the button came up, in AppKit coordinates.
    let point: CGPoint
    let gate: DropGate
}

/// Finishing a drag: Swap (`CommandExecutor+Swap.swift`) and Drag to snap, which takes the Ring's own path.
extension CommandExecutor {
    /// Whether dragging a window of this app may do anything.
    func allowsDrag(of bundleID: String?) -> Bool {
        !(bundleID.map(model.settings.excludedBundleIDs.contains) ?? false)
    }

    /// Reads what a drag of `window` can do, once, as it begins. Every read is off the main thread.
    func planDrag(of window: WindowRef, dragged: DraggedWindow, ticket: WindowMutationContext.Ticket) async -> DragPlan {
        var plan = DragPlan(window: window, before: dragged.frame, ticket: ticket, surroundings: SnapSurroundings(current: dragged.frame))
        if let group = await swapGroup(for: window, dragged: dragged, ticket: ticket) {
            plan.members = group.members
            plan.board = group.board
            plan.reserved = group.reserved
        }
        guard model.settings.dragSnap.enabled, model.settings.preview.showNeighbourGoals, snapMovesNeighbours(of: window) else { return plan }
        for display in displays.displays where !Task.isCancelled {
            let read = await readNeighbours(of: window, current: plan.before, on: display, ticket: ticket)
            plan.surroundings.groups[display.id.storageKey] = read.group
            if read.group.isCertain { plan.surroundings.limits = read.limits }
        }
        return plan
    }

    /// Where an edge snap sends the window. Nil once its display has gone.
    func edgeSnapGoal(_ target: EdgeSnapTarget, for plan: DragPlan) -> (display: DisplayContext, frame: CGRect)? {
        guard let display = displays.displays.first(where: { $0.id.storageKey == target.display }) else { return nil }
        return (display, TargetResolver.frame(for: .action(target.action), display: display, current: plan.before))
    }

    /// The display is the drop's from the moment the button is up. Otherwise the watcher, whose debounce can end around
    /// then, would start moving the neighbour for the hand's own move before the drop claimed it.
    func holdForDrop(_ drop: WindowDrop) {
        releaseDrop()
        windowDrop = drop
        splitWatcher.beginOwnMove()
        // A gap whose windows are already moving would resize the one just dropped. One only waiting is left to wait, for
        // the drop may yet be called off.
        splitWatcher.stopMovingFills()
        for key in displays.displays.map(\.id.storageKey) {
            splitWatcher.stopSolo(on: key)
            splitWatcher.cancelLearning(on: key)
        }
        dropHold = Task { [weak self] in
            // Should the command never arrive, the display isn't held for good.
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { self?.releaseDrop() }
        }
    }

    /// Whether nothing has called the drop off. It is as old as its release, so any command made since is newer.
    func isOn(_ drop: WindowDrop) -> Bool { windowDrop?.token == drop.token && !drop.gate.isOff }

    /// ⌃⌥Z before the drop has moved anything takes back the drop, not the step before it. False once it has begun.
    func callOffDrop() -> Bool {
        guard let drop = windowDrop, drop.gate.callOff() else { return false }
        releaseDrop()
        let app = HelpEvent.appName(drop.plan.window)
        let command: HelpEvent.StoppedCommand = if case let .swap(slot) = drop.goal, drop.plan.members.indices.contains(slot) {
            .swap(app: app, other: HelpEvent.appName(drop.plan.members[slot].window))
        } else { .snap(app: app) }
        reportStop(command, .undone, on: display(of: drop), source: .coach)
        return true
    }

    /// Gives the display back, and calls the drop off if it hasn't begun. Safe to call again.
    func releaseDrop() {
        guard let drop = windowDrop else { return }
        drop.gate.callOff()
        windowDrop = nil
        dropHold?.cancel()
        dropHold = nil
        splitWatcher.endOwnMove()
        splitWatcher.resumeStoppedFills()
    }

    func finishDrag(_ token: String, source: CommandSource) async throws(Failure) -> CommandResult {
        guard source == .hand, let drop = windowDrop, drop.token == token else { throw Failure(message: "That drag is already over") }
        // Command arrived: cancel the orphan-drop safety timer so a slow drag completion never releases `beginOwnMove` early.
        dropHold?.cancel()
        dropHold = nil
        defer { if windowDrop?.token == token { releaseDrop() } }
        guard Permissions.isAccessibilityTrusted else {
            throw Failure(message: "Tessera needs Accessibility permission to move windows")
        }
        try beginChanges()
        return await finish(drop)
    }

    /// Nothing moves while a button is down, or once anything the drag relied on has changed.
    func finish(_ drop: WindowDrop) async -> CommandResult {
        let plan = drop.plan, window = plan.window
        guard allowsDrag(of: window.bundleID), !splitWatcher.attendance.isAway(),
              await splitWatcher.mouseReleased(by: .now + .seconds(3)),
              let now = await windows.settledFrame(of: window),
              isOn(drop),
              !WindowDragTracker.isResized(plan.before, now) else { return Failure.overtaken.result }
        let ticket = windows.mutationContext.capture()
        guard let display = display(of: drop) else { return Failure(message: WindowService.changedMessage).result }
        let key = display.id.storageKey
        var involved: Set<String> = [key]
        if let sourceKey = DisplayResolver.display(containing: plan.before, in: displays.displays)?.id.storageKey {
            involved.insert(sourceKey)
        }
        // The same displays and Spaces as at the press, not the same layout version: the dragged window's own first moved
        // notification takes the layout for the hand, and can arrive after the plan was made.
        guard ticket.topology.contains(display), ticket.topologyVersion == plan.ticket.topologyVersion,
              involved.allSatisfy({ ticket.workspaces[$0] == plan.ticket.workspaces[$0] }),
              !Task.isCancelled else {
            return Failure(message: WindowService.changedMessage).result
        }
        let pause = splitWatcher.handPause(on: key, ticket: ticket, gate: drop.gate)
        return await WindowMutationScope.$ticket.withValue(ticket) {
            await WindowMutationScope.$handDrag.withValue(HandDrag(window: window, before: plan.before, now: now)) {
                await WindowMutationScope.$handPause.withValue(pause) {
                    switch drop.goal {
                    case let .snap(target): await finishSnap(target, drop: drop)
                    case let .swap(slot): await swap(drop, with: slot, on: display, now: now, pause: pause)
                    }
                }
            }
        }
    }

    private func display(of drop: WindowDrop) -> DisplayContext? {
        switch drop.goal {
        case let .snap(target): edgeSnapGoal(target, for: drop.plan)?.display
        case .swap: displays.displays.display(at: CGPoint(x: drop.plan.before.midX, y: drop.plan.before.midY))
        }
    }

    private func finishSnap(_ target: EdgeSnapTarget, drop: WindowDrop) async -> CommandResult {
        let window = drop.plan.window, began = Date()
        guard let goal = edgeSnapGoal(target, for: drop.plan) else { return Failure(message: WindowService.changedMessage).result }
        let result = await place(window, current: drop.plan.before, goal: goal.frame, destinationKey: goal.display.id.storageKey, source: .hand)
        // Whatever called it off speaks for itself.
        if result == .superseded, !isOn(drop) { return Failure.overtaken.result }
        await reportSnap(window, result, goal: goal.frame, began: began, source: .hand)
        switch result {
        case .applied: return .success
        case let .constrained(landed): return CommandResult(ok: true, message: Self.constrainedNote(window, goal: goal.frame, landed: landed))
        case .superseded: return Failure.overtaken.result
        case let .failed(reason): return Failure(message: reason).result
        }
    }
}
