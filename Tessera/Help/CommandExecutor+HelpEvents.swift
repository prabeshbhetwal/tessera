import AppKit
import TesseraCore

/// Journals the everyday moves for What Just Happened? Ring flicks, shortcuts, cycles and menu items all end here, so
/// the latest event is always the last thing Tessera did. `CoachPolicy` never shows a tip for these.
extension CommandExecutor {
    /// `window` landed where a command sent it. The neighbours count when a rebalance put them in the same group.
    func reportSnap(_ window: WindowRef, _ result: ApplyResult, source: CommandSource) {
        guard let landed = result.landed,
              let display = displays.displays.display(at: CGPoint(x: landed.midX, y: landed.midY)) else { return }
        var group: [(window: WindowRef, frame: CGRect)] = [(window, landed)]
        if model.settings.learnSplits, model.settings.splitRebalancesOnSnap,
           let cohort = splitWatcher.activeManagedCohort(on: display.id.storageKey, ticket: windows.mutationContext.capture()),
           cohort.contains(where: { $0.window == window && Self.sameFrame($0.frame, landed) }) {
            group = onScreenOrder(cohort, portrait: display.range.isPortrait)
        }
        let neighbours = group.filter { $0.window != window }.map { HelpEvent.appName($0.window) }
        onEvent?(.make(kind: .snapped(app: HelpEvent.appName(window), frame: landed, neighbours: neighbours),
                       source: source, display: display, group: group, split: nil, previous: nil))
    }

    /// Undo put windows back. `frames` holds where each one left and where it went (`WindowService.lastUndoneFrames`).
    func reportUndo(_ frames: [CGRect]) {
        guard let last = frames.last,
              let display = displays.displays.display(at: CGPoint(x: last.midX, y: last.midY)) else { return }
        onEvent?(HelpEvent(
            kind: .undone(windows: (frames.count + 1) / 2), source: .coach, displayKey: display.id.storageKey,
            displayName: HelpEvent.displayName(display), apps: [], frames: [],
            usable: GridGeometry.usableFrame(display.visibleFrame, profile: display.profile),
            portrait: display.range.isPortrait, key: nil, split: nil, previousSplit: nil))
    }
}
