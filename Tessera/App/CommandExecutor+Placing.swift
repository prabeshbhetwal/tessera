import AppKit
import os
import TesseraCore

/// Moving one window: what every command and the ring end in. Kept apart from `CommandExecutor.swift` for its line limit.
extension CommandExecutor {
    /// Moves `window` to `goal`, using the cross-display write order when the window changes display. `batch` tags the
    /// undo step (`WindowService.newBatch`).
    /// A `manual` move (a hotkey or the ring, not a Tile slot) supersedes automatic split work on the displays it
    /// touches, and takes the window out of any split it leaves.
    func place(_ window: WindowRef, current: CGRect?, goal: CGRect, batch: Int? = nil, manual: Bool = true,
               destinationKey: String? = nil, source: CommandSource? = nil) async -> ApplyResult {
        await notingPlaced {
            await placeNoted(window, current: current, goal: goal, batch: batch, manual: manual,
                             destinationKey: destinationKey, source: source)
        }
    }

    private func placeNoted(_ window: WindowRef, current: CGRect?, goal: CGRect, batch: Int?, manual: Bool,
                            destinationKey: String?, source: CommandSource?) async -> ApplyResult {
        guard interactivePlacementAllowed(source: source, window: window) else {
            return .failed("This app is excluded in Tessera settings")
        }
        let original = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        if let destinationKey, !original.topology.keys.contains(destinationKey) {
            return .failed(WindowService.changedMessage)
        }
        guard manual else {
            return await placeAlone(window, goal: goal, batch: batch, destinationKey: destinationKey, ticket: original)
        }
        // A drop still waiting for the hand is older than this command.
        if WindowMutationScope.handDrag == nil { releaseDrop() }
        manualPlacements += 1
        if batch == nil,
           let balanced = await placeWithRebalance(window, current: current, goal: goal,
                                                   destinationKey: destinationKey, ticket: original) {
            return balanced
        }
        let overrides = splitWatcher.manualOverrides(window, goal: goal, ticket: original)
        let height = original.topology.primaryHeight
        var relevant = overrides
        if let destinationKey { relevant.insert(destinationKey) }
        for frame in [current, goal].compactMap({ $0 }) {
            if let key = original.topology.key(containing: CoordinateSpace.toAX(frame, primaryHeight: height)) {
                relevant.insert(key)
            }
        }
        let interrupted = relevant.map { splitWatcher.snapshotWorkspace($0, ticket: original) }
        guard mayClaimLayout else { return .superseded }
        guard let next = windows.mutationContext.overridingLayouts(original, on: relevant) else {
            return stopped(original, on: relevant)
        }
        splitWatcher.explicitLayout(on: relevant, ticket: next)
        return await placeAlone(window, goal: goal, batch: batch, destinationKey: destinationKey, ticket: next,
                                leaving: overrides, interrupted: interrupted)
    }

    /// False for a drop that something newer called off. Claiming the display then would leave the newer command with a
    /// ticket that no longer holds, so this is asked right before each claim, with nothing awaited in between.
    var mayClaimLayout: Bool { WindowMutationScope.handPause?.isCalledOff != true }

    /// For a move that stopped after claiming its displays. A drop that was called off has moved nothing, so what its
    /// claim `interrupted` carries on, except where a newer command has the display.
    func superseded(_ interrupted: [WorkspaceSnapshot], ticket: WindowMutationContext.Ticket) -> ApplyResult {
        if !mayClaimLayout { splitWatcher.resumeInterrupted(interrupted, ticket: ticket) }
        return .superseded
    }

    /// Moves one window under `ticket`, neighbours untouched. The splits it leaves (`leaving`) are given up once it has
    /// landed: when its app refuses instead, they and the work the move interrupted carry on.
    func placeAlone(_ window: WindowRef, goal: CGRect, batch: Int? = nil, destinationKey: String?,
                    ticket: WindowMutationContext.Ticket, leaving: Set<String> = [],
                    interrupted: [WorkspaceSnapshot] = []) async -> ApplyResult {
        await WindowMutationScope.$ticket.withValue(ticket) {
            // Our writes must not be learned as hand adjustments. The actor chooses cross-display write order
            // from its current readback, and validates the named destination against the same topology ticket.
            splitWatcher.beginOwnMove()
            defer { splitWatcher.endOwnMove() }
            let receipt = OSAllocatedUnfairLock(initialState: MoveReceipt())
            let result = await windows.apply(goal, to: window, primaryHeight: ticket.topology.primaryHeight,
                                             crossingDisplays: false, duration: model.glideSeconds, batch: batch,
                                             destinationKey: destinationKey, receipt: receipt)
            // Nothing is awaited between here and `reportSnap`, so no other snap's can take its place.
            snapReceipt = receipt.withLock { $0 }
            if result.landed != nil {
                // A display a newer command has taken since is no longer this move's to change.
                let left = leaving.filter { windows.mutationContext.isCurrent(ticket, on: [$0], refreshSpaces: true) }
                if !left.isEmpty { splitWatcher.relinquish(left, windows: [window]) }
            } else if result.failed {
                splitWatcher.resumeInterrupted(interrupted, ticket: ticket)
            }
            // `heldByMouse`: the person has the window in hand again.
            return [.failed(WindowService.overtakenMessage), .heldByMouse].contains(result) ? .superseded : result
        }
    }

    /// A move whose `ticket` no longer holds: a newer command has the display, or the display or Space changed. A display
    /// that came, went or moved is the reason, whatever the command noticed first.
    func stopped(_ ticket: WindowMutationContext.Ticket, on displays: Set<String>, reason: String = WindowService.changedMessage) -> ApplyResult {
        let context = windows.mutationContext
        if context.isOvertaken(ticket, on: displays) { return .superseded }
        return .failed(context.capture().topologyVersion == ticket.topologyVersion ? reason : WindowService.changedMessage)
    }

    /// `stopped`, for the commands that throw.
    func failure(_ ticket: WindowMutationContext.Ticket, on display: DisplayContext, reason: String) -> Failure {
        guard case let .failed(message) = stopped(ticket, on: [display.id.storageKey], reason: reason) else { return .overtaken }
        return Failure(message: message)
    }

    /// "Slack kept its minimum size", for a move whose window landed at a different size from `goal`.
    static func constrainedNote(_ window: WindowRef, goal: CGRect, landed: CGRect) -> String {
        let grew = landed.width > goal.width + 1 || landed.height > goal.height + 1
        return "\(HelpEvent.appName(window)) kept its \(grew ? "minimum" : "own") size"
    }

    /// An asynchronous lookup can finish after focus or the exclusions list changed.
    func interactivePlacementAllowed(source: CommandSource?, window: WindowRef? = nil) -> Bool {
        guard source == .hotkey || source == .ring else { return true }
        let excluded = model.settings.excludedBundleIDs
        if let bundle = window?.bundleID, excluded.contains(bundle) { return false }
        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier.map { !excluded.contains($0) } ?? true
    }
}
