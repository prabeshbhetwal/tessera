import AppKit
import TesseraCore

/// Journals the everyday moves for What Just Happened? Ring flicks, shortcuts, cycles and menu items all end here, and
/// so does every command that stopped early. `CoachPolicy` never shows a tip for these.
extension CommandExecutor {
    /// `window` landed where a command sent it, or didn't. `cycle` when a cycle chose the place. `asked` when the person
    /// did so before the move `began`.
    func reportSnap(_ window: WindowRef, _ result: ApplyResult, goal: CGRect, began: Date, source: CommandSource,
                    cycle: HelpEvent.CycleStep? = nil, asked: Date? = nil) async {
        let followers = snapFollowers, receipt = snapReceipt
        snapFollowers = nil
        snapReceipt = nil
        let reason: HelpEvent.StopReason
        switch result {
        case let .applied(landed), let .constrained(landed):
            if let event = HelpEvent.snapped(window, landed: landed, followers: followers, cycle: cycle, source: source,
                                             displays: displays.displays) {
                onEvent?(event)
                onSnap?(window, event, receipt ?? MoveReceipt(), asked ?? began)
            }
            return
        case let .failed(message): reason = .failed(message)
        case .superseded:
            switch await windows.undoTook(window, since: began) {
            case true?: return  // Undo's own entry says that it put the window back
            case false?: reason = .undone
            case nil: reason = .overtaken
            }
        }
        // The display it was sent to may have gone, and that is what the entry has to say.
        reportStop(.snap(app: HelpEvent.appName(window)), reason,
                   on: DisplayResolver.display(containing: goal, in: displays.displays) ?? displays.displays.inUse,
                   began: began, source: source)
    }

    func reportUndo(_ result: UndoResult) {
        if let event = HelpEvent.undone(result, displays: displays.displays) { onEvent?(event) }
    }

    func reportRedo(_ result: UndoResult) {
        if let event = HelpEvent.redone(result, displays: displays.displays) { onEvent?(event) }
    }

    /// Journals an Undo or Redo that moved nothing, and returns why.
    func stoppedUndo(_ failure: Failure, _ result: UndoResult, began: Date, command: HelpEvent.StoppedCommand = .undo) -> Failure {
        reportStop(command, failure.stopReason, on: displays.displays.first { $0.id.storageKey == result.leftOn }
            ?? displays.displays.display(at: PointerLocation.current()), began: began, source: .coach)
        return failure
    }

    /// Nothing is journalled for a command that never had a display, or whose caller cancelled it.
    func reportStop(_ command: HelpEvent.StoppedCommand, _ reason: HelpEvent.StopReason, on display: DisplayContext?,
                    began: Date = Date(), source: CommandSource) {
        guard !Task.isCancelled, let display else { return }
        onEvent?(.windowless(.stopped(command, reason), source: source, date: reason == .overtaken ? began : Date(), display: display))
    }
}

extension CommandExecutor.Failure {
    var stopReason: HelpEvent.StopReason {
        switch cause {
        case .failed: .failed(message)
        case .overtaken: .overtaken
        case .undone: .undone
        }
    }
}
