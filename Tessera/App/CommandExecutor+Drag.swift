import AppKit
import TesseraCore

/// What Tessera worked out about a window as the person began to drag it.
struct DragPlan {
    let window: WindowRef
    /// Where the window stood before the drag.
    let before: CGRect
    let ticket: WindowMutationContext.Ticket
    /// The tiled group the window is in, itself first, in the order of `board`'s slots. Empty when it is in none.
    var members: ManagedWindowGroup = []
    var board: SwapBoard?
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
            plan = DragPlan(window: window, before: group.members[0].frame, ticket: ticket, members: group.members, board: group.board,
                            surroundings: SnapSurroundings(current: group.members[0].frame))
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
        splitWatcher.cancelLayouts(Set(displays.displays.map(\.id.storageKey)))
        dropHold = Task { [weak self] in
            // Should the command never arrive, the display isn't held for good.
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { self?.releaseDrop() }
        }
    }

    /// Gives the display back. Safe to call again.
    func releaseDrop() {
        guard windowDrop != nil else { return }
        windowDrop = nil
        dropHold?.cancel()
        dropHold = nil
        splitWatcher.endOwnMove()
    }

    func finishDrag(_ token: String, source: CommandSource) async throws(Failure) -> CommandResult {
        guard source == .hand, let drop = windowDrop, drop.token == token else { throw Failure(message: "That drag is already over") }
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
              // Esc, a lock or the Ring came while it waited: the drag is over, and nothing moves.
              windowDrop?.token == drop.token,
              !WindowDragTracker.isResized(plan.before, now) else { return Failure.overtaken.result }
        let ticket = windows.mutationContext.capture()
        guard let display = display(of: drop) else { return Failure(message: WindowService.changedMessage).result }
        let key = display.id.storageKey
        guard ticket.topology.contains(display), ticket.topologyVersion == plan.ticket.topologyVersion,
              ticket.workspaces[key] == plan.ticket.workspaces[key], !Task.isCancelled else {
            return Failure(message: WindowService.changedMessage).result
        }
        let pause = splitWatcher.handPause(on: key, ticket: ticket)
        return await WindowMutationScope.$ticket.withValue(ticket) {
            await WindowMutationScope.$handDrag.withValue(HandDrag(window: window, before: plan.before, now: now)) {
                await WindowMutationScope.$handPause.withValue(pause) {
                    switch drop.goal {
                    case let .snap(target): await finishSnap(target, plan: plan)
                    case let .swap(slot): await swap(plan, with: slot, on: display, now: now, pointer: drop.point, pause: pause)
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

    private func finishSnap(_ target: EdgeSnapTarget, plan: DragPlan) async -> CommandResult {
        guard let goal = edgeSnapGoal(target, for: plan) else { return Failure(message: WindowService.changedMessage).result }
        do {
            let note = try await move(plan.window, from: plan.before, to: goal.frame, destination: goal.display, source: .hand)
            return CommandResult(ok: true, message: note)
        } catch { return error.result }
    }
}
