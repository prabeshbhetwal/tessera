import CoreGraphics
import TesseraCore

/// Journals the everyday moves for What Just Happened? Ring flicks, shortcuts, cycles and menu items all end here, so
/// the latest event is always the last thing Tessera did. `CoachPolicy` never shows a tip for these.
extension CommandExecutor {
    /// `window` landed where a command sent it; `cycle` when a cycle chose the place.
    func reportSnap(_ window: WindowRef, _ result: ApplyResult, source: CommandSource, cycle: HelpEvent.CycleStep? = nil) {
        let followers = snapFollowers
        snapFollowers = nil
        guard let landed = result.landed,
              let event = HelpEvent.snapped(window, landed: landed, followers: followers, cycle: cycle, source: source,
                                            displays: displays.displays) else { return }
        onEvent?(event)
    }

    /// Undo put windows back; `restored` is where each one now sits.
    func reportUndo(_ restored: [CGRect]) {
        if let event = HelpEvent.undone(restored, displays: displays.displays) { onEvent?(event) }
    }
}
