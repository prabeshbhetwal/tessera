import CoreGraphics
import Foundation
import TesseraCore

/// What a command changed besides window frames. It travels with the command's undo step, so undoing that step (and a
/// later Redo of it) never has to guess which change belonged to it.
struct UndoStepChanges: Sendable {
    var split: SplitChange?
    var workspaces: [WorkspaceChange] = []
    /// Groups that waited behind a window covering them until Undo took it away, for Redo to have wait again.
    var focusPaused: Set<SplitWorkspaceStore.Key> = []

    var isEmpty: Bool { split == nil && workspaces.isEmpty && focusPaused.isEmpty }
}

/// A display's tiled group as it was before a command, and the members the command left watched there.
struct WorkspaceChange: Sendable {
    let before: WorkspaceSnapshot
    /// Undo leaves the workspace alone once its group is no longer this one: something newer has changed it.
    let members: [WindowRef]
    /// What the command itself changed about which groups learn, oldest first (see `LearningEdits`).
    let learning: [LearningEdit]
}

/// A display's groups that must not learn (Tile Evenly), and which choice (a Tile, Remember Split) decided that for each,
/// so choosing the same again still counts as newer.
struct LearningState: Sendable, Equatable {
    let noLearn: Set<SplitKey>
    let choices: [SplitKey: Int]
}

/// One change a command made, read as it made it.
struct LearningEdit: Sendable {
    let before: LearningState
    let after: LearningState
}

/// A command's own changes to which groups learn. Someone else can choose while its windows move, so it never compares
/// the start with the end: that would take their choice for its own.
@MainActor final class LearningEdits {
    private(set) var all: [LearningEdit] = []

    /// Joined to the edit before it unless someone chose in between.
    func add(_ edit: LearningEdit) {
        if let last = all.last, last.after == edit.before { all[all.count - 1] = LearningEdit(before: last.before, after: edit.after) }
        else { all.append(edit) }
    }
}

struct WorkspaceSnapshot: Sendable {
    let key: SplitWorkspaceStore.Key
    let record: SplitWorkspaceStore.Record?
    /// The space a closed window left was still being filled.
    let recovering: Bool
}

/// What one Undo or Redo did: the outcome, both ends of every window it moved (AppKit frames), and the restored step's changes.
struct UndoResult: Sendable {
    let outcome: UndoOutcome
    var frames: [CGRect] = []
    /// Where each window it verifiably put back now sits (AppKit frames), including one that never had to move.
    var restored: [CGRect] = []
    /// How many of `restored` never had to move.
    var alreadyInPlace = 0
    /// The display (storage key) of the unfinished Tile it stopped.
    var stoppedTile: String?
    /// The windows that the unfinished command it stopped was still moving.
    var stopped: [WindowRef] = []
    /// The display (storage key) of the first window that did not go back.
    var leftOn: String?
    var changes: UndoStepChanges?
    /// Marker of the latest completed step selected by Undo, when it was still at the top of the history.
    var undoneMarker: Int?
    /// Live windows of the step that did not go back: their app refused, or a newer command has them.
    var refused: [WindowRef] = []
    var overtaken: [WindowRef] = []
    /// The windows it moved, the other way round.
    var reversed: [ReversedMove] = []
    /// The moves still to be made, and where each window stands now.
    var kept: [(move: WindowUndoHistory.Move, standing: CGRect?)] = []
    /// The step that reverses this one, to attach its other changes to: a redo step's ID after an Undo, an undo batch after
    /// a Redo.
    var reverseStep: Int?
    /// A Redo left a window alone because someone had just moved it.
    var movedByHand = false
    /// When the Redo ran, in the order of commands (`WindowUndoHistory`).
    var redoOrder: Int?
}

/// A window an Undo or Redo has moved: `move` puts it back where it was, from where it is `standing` now.
struct ReversedMove: Sendable {
    let move: WindowUndoHistory.Move
    let standing: RestingFrame.Value
}

/// What the window actor remembers so that What Just Happened? can say what Undo stopped. Undo itself never reads it.
struct UndoReports {
    /// The display (storage key) of each Tile under way, by batch.
    var tiles: [Int: String] = [:]
    /// The batches Undo has stopped, and whether it found anything to put back.
    var stopped: [Int: Bool] = [:]
    /// When Undo last took each window, and whether it found anything to put back.
    var taken: [WindowUndoHistory.Key: (at: Date, moved: Bool)] = [:]
}
