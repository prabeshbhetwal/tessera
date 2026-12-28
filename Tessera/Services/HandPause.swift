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
    /// The user has arranged the windows since the move began.
    private(set) var handMoved = false
    private(set) var gaveUp = false

    init(mouseDown: @escaping () -> Bool, released: @escaping () async -> Bool = { false }) {
        self.mouseDown = mouseDown
        self.released = released
        heldInLane = Self.anyButtonDown
    }

    fileprivate enum Wait { case none, released, over }

    fileprivate func wait() async -> Wait {
        if handMoved || gaveUp { return .over }
        guard held else { return .none }
        let deadline = ContinuousClock.now + Self.limit
        while held {
            guard .now < deadline else { gaveUp = true; break }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return .over }
        }
        return .released
    }

    fileprivate func noteHandMove() { handMoved = true }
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

extension ApplyResult {
    /// Nothing was written: a mouse button was held when the window's first write came up. Never leaves a grouped move.
    static let heldByMouse = ApplyResult.failed("heldByMouse")
}

extension WindowService {
    /// True when the current move may put its windows back: no button is held, whatever else the user did meanwhile.
    func mayPutBack() async -> Bool { await WindowMutationScope.handPause?.waitToPutBack() ?? true }

    /// True when the current move may write now. `seen` is where it last saw its windows. Without a button held, only
    /// the `settled` ones count as moved by hand (a quick drag since): a window still loading also moves by itself.
    func mayWrite(_ seen: [(window: WindowRef, frame: CGRect?)] = [], settled: Set<Int> = []) async -> Bool {
        guard let pause = WindowMutationScope.handPause else { return true }
        func moved(_ indices: some Sequence<Int>) -> Bool {
            indices.contains { index in
                guard let before = seen[index].frame, let now = frame(of: seen[index].window) else { return false }
                return !Self.matches(before, now)
            }
        }
        switch await pause.wait() {
        case .over: return false
        case .none:
            guard moved(settled) else { return true }
            await pause.noteHandMove()
            return false
        case .released:
            let moved = moved(seen.indices)
            if moved { await pause.noteHandMove() }
            let gaveUp = await pause.gaveUp
            return !moved && !gaveUp
        }
    }
}
