import AppKit
import TesseraCore

/// Moving one window: what every command and the ring end in. Kept apart from `CommandExecutor.swift` for its line limit.
extension CommandExecutor {
    /// Moves `window` to `goal`, using the cross-display write order when the window changes display. `batch` tags the
    /// undo step (`WindowService.newBatch`).
    /// A `manual` move (a hotkey or the ring, not a Tile slot) supersedes automatic split work on the displays it
    /// touches, and takes the window out of any split it leaves.
    func place(_ window: WindowRef, current: CGRect?, goal: CGRect, batch: Int? = nil, manual: Bool = true,
               destinationKey: String? = nil, source: CommandSource? = nil) async -> ApplyResult {
        guard interactivePlacementAllowed(source: source, window: window) else {
            return .failed("This app is excluded in Tessera settings")
        }
        let original = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        if let destinationKey, !original.topology.keys.contains(destinationKey) {
            return .failed(WindowService.changedMessage)
        }
        if manual, batch == nil,
           let balanced = await placeWithRebalance(window, current: current, goal: goal,
                                                   destinationKey: destinationKey, ticket: original) {
            return balanced
        }
        var ticket = original
        if manual {
            let overrides = splitWatcher.manualOverrides(window, goal: goal, ticket: original)
            let height = original.topology.primaryHeight
            var relevant = overrides
            if let destinationKey { relevant.insert(destinationKey) }
            for frame in [current, goal].compactMap({ $0 }) {
                if let key = original.topology.key(containing: CoordinateSpace.toAX(frame, primaryHeight: height)) {
                    relevant.insert(key)
                }
            }
            guard let next = windows.mutationContext.overridingLayouts(original, on: relevant) else {
                return .failed(WindowService.changedMessage)
            }
            ticket = next
            splitWatcher.explicitLayout(on: relevant, ticket: next)
            if !overrides.isEmpty { splitWatcher.relinquish(overrides, windows: [window]) }
        }
        return await WindowMutationScope.$ticket.withValue(ticket) {
            // Our writes must not be learned as hand adjustments. The actor chooses cross-display write order
            // from its current readback, and validates the named destination against the same topology ticket.
            splitWatcher.beginOwnMove()
            defer { splitWatcher.endOwnMove() }
            return await windows.apply(goal, to: window, primaryHeight: ticket.topology.primaryHeight,
                                       crossingDisplays: false, duration: model.glideSeconds, batch: batch,
                                       destinationKey: destinationKey)
        }
    }

    /// An asynchronous lookup can finish after focus or the exclusions list changed.
    func interactivePlacementAllowed(source: CommandSource?, window: WindowRef? = nil) -> Bool {
        guard source == .hotkey || source == .ring else { return true }
        let excluded = model.settings.excludedBundleIDs
        if let bundle = window?.bundleID, excluded.contains(bundle) { return false }
        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier.map { !excluded.contains($0) } ?? true
    }
}
