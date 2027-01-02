import CoreGraphics
import Foundation
import TesseraCore

/// `WindowService`'s undo state: chronological steps, each holding the windows one ⌃⌥Z restores and the frame each
/// had before its move. Frames are AX coordinates; each also notes its display, so Undo can map it onto a display
/// that is still connected.
struct WindowUndoHistory {
    enum Key: Hashable {
        case window(CGWindowID)
        case element(Int)
    }

    typealias Move = (key: Key, ref: WindowRef, frame: CGRect, placement: WindowPlacementSnapshot?)

    /// One undo step: usually one window, several for a batch (a Tile, or neighbours following a resize).
    private struct Step {
        var moves: [Move]
        var batch: Int?
        /// When the command behind it started (`WindowService` orders moves and batches on one counter). Undo takes
        /// the step whose command started last, so a hotkey move made during a Tile undoes before the Tile does.
        let order: Int
        /// What the command changed besides frames (see `attach`).
        var changes: UndoStepChanges?
        /// Before the first partial Undo write, including the display that owned that frame.
        var origins: [Key: RestingFrame.Value] = [:]
    }

    static let maxSteps = 500

    private var steps: [Step] = []
    private var nextBatch = 0
    /// Bumped whenever the steps change (a push, a merge that joins steps, a pop), so a caller can tell whether the
    /// latest step is still the one it saw.
    private(set) var marker = 0

    /// A fresh tag for moves that should undo together; pass it to `push`, then `merge` once they are done.
    mutating func newBatch() -> Int {
        nextBatch += 1
        return nextBatch
    }

    /// Records `frame` as where `ref` was before a move, as its own step tagged `batch`. Returns `marker` while the next
    /// undo takes back exactly this step; nil when a move that started later is already recorded.
    @discardableResult
    mutating func push(_ frame: CGRect, for ref: WindowRef, key: Key, batch: Int?, order: Int,
                       placement: WindowPlacementSnapshot? = nil) -> Int? {
        marker += 1
        steps.append(Step(moves: [(key, ref, frame, placement)], batch: batch, order: order))
        if steps.count > Self.maxSteps { steps.removeFirst(steps.count - Self.maxSteps) }
        return latestIndex == steps.indices.last ? marker : nil
    }

    /// Joins the steps tagged `batch` into the first of them. A tagged step for a window that another step moved in
    /// the meantime (a hotkey during a glide) stays separate, so every window still undoes in the order it moved.
    /// Returns `marker` when the merged step is the latest in the history, so the next undo takes back exactly this
    /// batch; nil when no step carries `batch` (every move failed) or another step came after it.
    @discardableResult
    mutating func merge(batch: Int) -> Int? {
        guard let first = steps.firstIndex(where: { $0.batch == batch }) else { return nil }
        var movedSince = Set<Key>()
        var joined: [Int] = []
        for index in steps.indices.dropFirst(first + 1) {
            let keys = Set(steps[index].moves.map(\.key))
            if steps[index].batch == batch, movedSince.isDisjoint(with: keys) {
                joined.append(index)
            } else {
                movedSince.formUnion(keys)
            }
        }
        if !joined.isEmpty {
            // A window moved twice in the batch (it followed a neighbour that landed short) undoes to where it began.
            var seen = Set(steps[first].moves.map(\.key))
            steps[first].moves += joined.flatMap { steps[$0].moves }.filter { seen.insert($0.key).inserted }
            for index in joined.reversed() { steps.remove(at: index) }
            marker += 1
        }
        return first == latestIndex ? marker : nil
    }

    /// The steps tagged `batch` carry on what `first` began: `merge` joins them. They stay their own when it left none.
    mutating func retag(_ batch: Int, as first: Int) {
        for index in steps.indices where steps[index].batch == batch { steps[index].batch = first }
    }

    /// Keeps what the finished command behind `batch` changed besides frames with its step, for Undo to take back too.
    /// False when the step is gone (Undo already took it): the caller takes the change back itself.
    mutating func attach(_ changes: UndoStepChanges, toBatch batch: Int) -> Bool {
        guard let index = steps.lastIndex(where: { $0.batch == batch }) else { return false }
        steps[index].changes = changes
        return true
    }

    /// `attach`, keeping what the step already holds.
    mutating func add(_ changes: UndoStepChanges, toBatch batch: Int) {
        guard let index = steps.lastIndex(where: { $0.batch == batch }) else { return }
        var all = steps[index].changes ?? UndoStepChanges()
        all.split = changes.split ?? all.split
        all.workspaces += changes.workspaces
        all.focusPaused.formUnion(changes.focusPaused)
        steps[index].changes = all
    }

    func isLatest(batch: Int) -> Bool { latestIndex.map { steps[$0].batch == batch } ?? false }
    func holds(batch: Int) -> Bool { steps.contains { $0.batch == batch } }

    /// The step whose command started last; the later one when two share an order.
    private var latestIndex: Int? { latestIndex(upTo: .max) }
    private func latestIndex(upTo ceiling: Int, excluding: Set<String> = []) -> Int? {
        steps.indices.filter { index in
            steps[index].order <= ceiling && (excluding.isEmpty || steps[index].moves.contains {
                !($0.ref.bundleID.map(excluding.contains) ?? false)
            })
        }
            .max { steps[$0].order == steps[$1].order ? $0 < $1 : steps[$0].order < steps[$1].order }
    }
    /// The order of the latest step, or -1 with none.
    var lastOrder: Int { lastOrder(upTo: .max) }
    func lastOrder(upTo ceiling: Int, excluding: Set<String> = []) -> Int {
        latestIndex(upTo: ceiling, excluding: excluding).map { steps[$0].order } ?? -1
    }

    /// Latest observed write order for a specific window. A rollback must still own that write.
    func latestMoveBelongs(to batch: Int, for key: Key) -> Bool {
        steps.last { step in step.moves.contains { $0.key == key } }?.batch == batch
    }

    /// True when a command started after `order` has moved the window too.
    func hasMove(of key: Key, after order: Int) -> Bool {
        steps.contains { $0.order > order && $0.moves.contains { $0.key == key } }
    }

    /// Removes every step tagged `batch` and returns their moves, oldest first: a batch Undo cancelled midway.
    mutating func takeBatch(_ batch: Int) -> [Move] {
        let moves = steps.filter { $0.batch == batch }.flatMap(\.moves)
        steps.removeAll { $0.batch == batch }
        if !moves.isEmpty { marker += 1 }
        return moves
    }

    /// Removes rolled-back windows from `batch` while preserving pinned windows that stayed at their goals.
    mutating func removeKeys(_ keys: Set<Key>, fromBatch batch: Int) {
        guard !keys.isEmpty else { return }
        var changed = false
        for index in steps.indices.reversed() where steps[index].batch == batch {
            let before = steps[index].moves.count
            steps[index].moves.removeAll { keys.contains($0.key) }
            if steps[index].moves.count != before { changed = true }
            if steps[index].moves.isEmpty { steps.remove(at: index) }
        }
        if changed { marker += 1 }
    }

    /// Takes the most recent step of the commands started up to `ceiling`: each of its windows with the frame to
    /// restore. Nil when there are no steps left.
    mutating func popStep(upTo ceiling: Int, excluding: Set<String> = [], requireLatest: Bool = false)
        -> (moves: [Move], order: Int, changes: UndoStepChanges?, origins: [Key: RestingFrame.Value], marker: Int?)? {
        guard let index = latestIndex(upTo: ceiling, excluding: excluding) else { return nil }
        let stepMarker = index == latestIndex ? marker : nil
        guard !requireLatest || stepMarker != nil else { return nil }
        let step = steps.remove(at: index)
        marker += 1
        return (step.moves, step.order, step.changes, step.origins, stepMarker)
    }

    /// Keeps only the unresolved members of an Undo at the original command order. `changes` goes back with them when
    /// Undo restored nothing, so the next try takes it back. The step goes in before any newer one: `latestMoveBelongs`
    /// and `merge` read the order of the writes from the order of the steps. A Redo adds its step the same way, tagged
    /// `batch` for `attach`.
    mutating func reinstate(_ moves: [Move], order: Int, changes: UndoStepChanges?, batch: Int? = nil,
                            origins: [Key: RestingFrame.Value] = [:]) {
        guard !moves.isEmpty else { return }
        marker += 1
        steps.insert(Step(moves: moves, batch: batch, order: order, changes: changes, origins: origins),
                     at: steps.firstIndex { $0.order > order } ?? steps.endIndex)
    }
}
