import CoreGraphics
import TesseraCore

/// What a command changed besides window frames. It travels with the command's undo step, so undoing that step (and a
/// later Redo of it) never has to guess which change belonged to it.
struct UndoStepChanges: Sendable {
    var split: SplitChange?
    var workspaces: [WorkspaceChange] = []
}

/// A display's tiled group as it was before a command, and the members the command left watched there.
struct WorkspaceChange: Sendable {
    let before: WorkspaceSnapshot
    /// Undo leaves the workspace alone once its group is no longer this one: something newer has changed it.
    let members: [WindowRef]
    /// Which of the display's groups must not learn once the command was done.
    let learning: LearningState
}

/// A display's groups that must not learn (Tile Evenly), and which choice (a Tile, Remember Split) decided that for each,
/// so choosing the same again still counts as newer.
struct LearningState: Sendable {
    let noLearn: Set<SplitKey>
    let choices: [SplitKey: Int]
}

struct WorkspaceSnapshot: Sendable {
    let key: SplitWorkspaceStore.Key
    let record: SplitWorkspaceStore.Record?
    let learning: LearningState
    /// The space a closed window left was still being filled.
    let recovering: Bool
}

/// What one Undo did: the outcome, both ends of every window it moved (AppKit frames), and the restored step's changes.
struct UndoResult: Sendable {
    let outcome: UndoOutcome
    var frames: [CGRect] = []
    var changes: UndoStepChanges?
    /// Live windows of the step that did not go back: their app refused, or a newer command has them.
    var refused: [WindowRef] = []
    var overtaken: [WindowRef] = []
}
