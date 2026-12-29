import AppKit
import os
import TesseraCore

/// Goes with a move nobody asked for (`WindowMutationScope.handPause`): each of its writes waits until no mouse button
/// is held, and the move stops where it is once one of its windows was moved by hand during such a wait. A move the user
/// asked for has none, so it never waits. A glide that has begun when the button goes down is left to finish.
/// Windows it had moved by then go back, except any the user moved.
@MainActor
final class HandPause {
    /// How long the move, or a fill still looking, waits for a held button. A later retry takes over from there.
    static var limit: Duration = .seconds(10)

    /// Asked on a window's write lane, off the main actor. The native checks replace it.
    static var anyButtonDown: @Sendable () -> Bool = { NSEvent.pressedMouseButtons != 0 }

    private let mouseDown: () -> Bool
    nonisolated let heldInLane: @Sendable () -> Bool
    /// Waits past `limit`, for windows to go back once the button is up; false when they no longer should.
    private let released: () async -> Bool
    /// Set for a drop, which anything newer may call off until its first write.
    private let gate: DropGate?
    /// The user has arranged the windows since the move began.
    private(set) var handMoved = false
    private(set) var gaveUp = false
    /// False for windows that don't depend on each other: one moved by hand stays the user's and the others still go.
    private let stopsAtHandMove: Bool

    init(mouseDown: @escaping () -> Bool, gate: DropGate? = nil, stopsAtHandMove: Bool = true,
         released: @escaping () async -> Bool = { false }) {
        self.mouseDown = mouseDown
        self.stopsAtHandMove = stopsAtHandMove
        self.released = released
        self.gate = gate
        heldInLane = Self.anyButtonDown
    }

    /// Something newer has called this move off, and it hasn't written anything yet.
    var isCalledOff: Bool { gate?.isOff == true }

    /// Whether a window's first write must stay back. Asked on its write lane.
    nonisolated var holdsFirstWrite: @Sendable () -> Bool {
        { [heldInLane, gate] in heldInLane() || gate?.begin() == false }
    }

    fileprivate enum Wait { case none, released, over }

    fileprivate func wait() async -> Wait {
        if handMoved || gaveUp || isCalledOff { return .over }
        guard held else { return .none }
        let deadline = ContinuousClock.now + Self.limit
        while held {
            guard .now < deadline else { gaveUp = true; break }
            if isCalledOff { return .over }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return .over }
        }
        return .released
    }

    fileprivate func noteHandMove() { if stopsAtHandMove { handMoved = true } }
    fileprivate func waitToPutBack() async -> Bool { held ? await released() : true }

    private var held: Bool { mouseDown() || heldInLane() }
}

/// An automatic move's first write of one window, checked on the write lane: it can queue behind another write of a slow
/// app for long enough that the user has begun to drag the window.
final class FirstWrite: Sendable {
    private enum State { case waiting, begun, held }
    private let state = OSAllocatedUnfairLock(initialState: State.waiting)
    private let mouseHeld: @Sendable () -> Bool

    init(mouseHeld: @escaping @Sendable () -> Bool) { self.mouseHeld = mouseHeld }

    var wasHeld: Bool { state.withLock { $0 == .held } }
    /// Once the first write has gone ahead, the rest of the move follows.
    func mayBegin() -> Bool {
        state.withLock { state in
            if state == .waiting { state = mouseHeld() ? .held : .begun }
            return state == .begun
        }
    }
}

/// A window the person has just let go of: where it stood before they picked it up, and where they dropped it.
struct HandDrag: Sendable {
    let window: WindowRef
    let before: CGRect
    let now: CGRect
}

extension ApplyResult {
    /// Nothing was written: a mouse button was held when the window's first write came up. Never leaves a grouped move.
    static let heldByMouse = ApplyResult.failed("heldByMouse")
}

extension WindowService {
    /// True when the current move may put its windows back: no button is held, whatever else the user did meanwhile.
    /// After a wait that gave up, a window no longer where the move last saw it (`seen`) was moved by hand.
    func mayPutBack(_ seen: [(window: WindowRef, frame: CGRect?)] = []) async -> Bool {
        guard let pause = WindowMutationScope.handPause else { return true }
        let released = await pause.waitToPutBack()
        if await pause.gaveUp, moved(seen) { await pause.noteHandMove() }
        return released
    }

    private func moved(_ seen: some Sequence<(window: WindowRef, frame: CGRect?)>) -> Bool {
        seen.contains { entry in
            guard let before = entry.frame, let now = frame(of: entry.window) else { return false }
            return !Self.matches(before, now)
        }
    }

    /// True when the current move may write now. `seen` is where it last saw its windows. Without a button held, only
    /// the `settled` ones count as moved by hand (a quick drag since): a window still loading also moves by itself.
    func mayWrite(_ seen: [(window: WindowRef, frame: CGRect?)] = [], settled: Set<Int> = []) async -> Bool {
        guard let pause = WindowMutationScope.handPause else { return true }
        switch await pause.wait() {
        case .over: return false
        case .none:
            guard moved(settled.map { seen[$0] }) else { return true }
            await pause.noteHandMove()
            return false
        case .released:
            let moved = moved(seen)
            if moved { await pause.noteHandMove() }
            let gaveUp = await pause.gaveUp
            return !moved && !gaveUp
        }
    }
}
