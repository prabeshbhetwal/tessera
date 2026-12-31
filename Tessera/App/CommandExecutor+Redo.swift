import AppKit
import TesseraCore

/// ⌃⌥⇧Z, and what Undo and Redo share.
extension CommandExecutor {
    /// Returns what to say besides "Redone": which windows did not go back, or nil when all of them did.
    func redoLast() async throws(Failure) -> String? {
        try beginChanges()
        let began = Date()
        await joinQueue()?.wait()
        defer { endTurn() }
        let excluded = Set(model.settings.excludedBundleIDs)
        switch await redoState() {
        case .ready: break
        case .busy: throw Self.redoMustWait
        case .nothing: throw Failure(message: "Nothing to redo")
        }
        splitWatcher.undoSupersedesRecovery()
        splitWatcher.cancelPendingWork(includingLooks: false)
        let ticket = windows.mutationContext.capture()
        // Bracketed like Undo, so automatic tiling neither learns from this nor answers it.
        splitWatcher.beginOwnMove()
        defer { splitWatcher.endOwnMove() }
        guard let result = await WindowMutationScope.$ticket.withValue(ticket, operation: { await windows.redoLast(excluding: excluded) })
        else { throw Self.redoMustWait }
        if let order = result.redoOrder { lastRedoOrder = order }
        let again = settle(result, ticket: ticket)
        if let step = result.reverseStep, !again.isEmpty { await windows.attachToRedone(again, batch: step) }
        switch result.outcome {
        case .restored:
            reportRedo(result)
            let left = result.refused + result.overtaken
            guard let first = left.first else { return nil }
            return "Redone · \(left.count == 1 ? "\(HelpEvent.appName(first)) isn’t" : "\(left.count) windows aren’t") back in place"
        case .nothing: throw Failure(message: "Nothing to redo")
        case let .refused(window):
            throw stoppedUndo(Failure(message: "Couldn’t redo the move for \(HelpEvent.appName(window))"), result, began: began, command: .redo)
        case .overtaken: throw stoppedUndo(.overtaken, result, began: began, command: .redo)
        case .changed: throw stoppedUndo(Failure(message: WindowService.changedMessage), result, began: began, command: .redo)
        case .layoutChanged: throw stoppedUndo(Failure(message: WindowService.layoutChangedMessage), result, began: began, command: .redo)
        }
    }

    /// Whether Redo has something to put back, for the menu.
    func canRedo() async -> Bool { await redoState() == .ready }

    /// A drop or a Tile still to move its windows comes first. If it moves none, the step is still there.
    private func redoState() async -> WindowService.RedoState {
        let state = await windows.redoState(excluding: Set(model.settings.excludedBundleIDs))
        return state == .ready && (windowDrop != nil || tileScan?.calledOff == false) ? .busy : state
    }

    private static let redoMustWait = Failure(message: "Wait for the current move to finish")

    // MARK: - Shared with Undo

    /// A press's place in the queue, held from the moment it joins.
    @MainActor final class Turn {
        private var hasCome = false
        private var waiter: CheckedContinuation<Void, Never>?

        func wait() async {
            if !hasCome { await withCheckedContinuation { waiter = $0 } }
        }

        func come() {
            hasCome = true
            waiter?.resume()
            waiter = nil
        }
    }

    /// Nil when no Undo or Redo is under way, so this one can go ahead. `undoing` stays set while it passes to the next in
    /// line, so no later one can slip in between.
    func joinQueue() -> Turn? {
        guard undoing else {
            undoing = true
            return nil
        }
        let turn = Turn()
        undoWaiters.append(turn)
        return turn
    }

    func endTurn() {
        if undoWaiters.isEmpty { undoing = false } else { undoWaiters.removeFirst().come() }
    }

    /// Once an Undo or Redo has moved its windows, takes over their displays and does the same to what the command changed
    /// besides frames. Returns what reverses that.
    func settle(_ result: UndoResult, ticket: WindowMutationContext.Ticket, forCard: Bool = false) -> UndoStepChanges {
        let context = windows.mutationContext
        var again = UndoStepChanges()
        // Only the displays it touched: a pending look elsewhere (an app still opening) carries on. A display that a
        // newer command took while the frames were going back is that command's.
        let epochs = context.snapshot().layoutEpochs
        let isOurs = { (key: String) in ticket.layoutEpochs[key, default: 0] == epochs[key, default: 0] }
        let touched = Set(result.frames.compactMap { frame in
            displays.displays.display(at: CGPoint(x: frame.midX, y: frame.midY))?.id.storageKey
        }).filter(isOurs)
        if !touched.isEmpty {
            context.supersedeLayouts(on: touched)
            for display in touched {
                let key = splitWatcher.workspaceKey(display)
                if splitWatcher.workspaceStore[key]?.focusPaused == true { again.focusPaused.insert(key) }
                splitWatcher.workspaceStore.setFocusPaused(false, at: key)
            }
            if forCard { splitWatcher.explicitLayout(on: touched, ticket: context.capture()) }
            else { splitWatcher.undoSupersedesRecovery(on: touched) }
        }
        guard var changes = result.changes else { return again }
        // Learning first: it says for itself whether anyone has chosen since, whoever has the display now.
        for change in changes.workspaces { splitWatcher.restoreLearning(change) }
        // A group with a window that a newer command has taken is that command's now.
        changes.workspaces.removeAll { change in
            !isOurs(change.before.key.display) || change.members.contains(where: result.overtaken.contains)
        }
        let reversed = takeBack(changes)
        (again.workspaces, again.split) = (reversed.workspaces, reversed.split)
        for key in changes.focusPaused { splitWatcher.workspaceStore.setFocusPaused(true, at: key) }
        return again
    }

    /// Takes back what an undone command changed besides frames, leaving anything a newer edit has replaced. Returns what
    /// does it again.
    @discardableResult func takeBack(_ changes: UndoStepChanges) -> UndoStepChanges {
        var again = UndoStepChanges(workspaces: changes.workspaces.compactMap(splitWatcher.reverse))
        guard let split = changes.split, !model.isReplacingSettings,
              let (splits, change) = split.reversed(in: model.settings.learnedSplits) else { return again }
        splitWatcher.cancelLearning(on: split.key.display)
        model.learn(splits)
        again.split = change
        return again
    }
}
