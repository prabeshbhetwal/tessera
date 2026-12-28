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
}

struct WorkspaceSnapshot: Sendable {
    let key: SplitWorkspaceStore.Key
    let record: SplitWorkspaceStore.Record?
    /// The display's groups that must not learn (Tile Evenly).
    let noLearn: Set<SplitKey>
    /// The space a closed window left was still being filled.
    let recovering: Bool
}

/// What one Undo did: the outcome, both ends of every window it moved (AppKit frames), and the restored step's changes.
struct UndoResult: Sendable {
    let outcome: UndoOutcome
    var frames: [CGRect] = []
    var changes: UndoStepChanges?
}
