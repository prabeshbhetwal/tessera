import AppKit
import TesseraCore

/// Goes with a move nobody asked for (`WindowMutationScope.handPause`): each of its writes waits until no mouse button
/// is held, and the move stops where it is once one of its windows was moved by hand during such a wait. A move the user
/// asked for has none, so it never waits. A glide that has begun when the button goes down is left to finish.
@MainActor
final class HandPause {
    /// How long the move, or a fill still looking, waits for a held button. A later retry takes over from there.
    static var limit: Duration = .seconds(10)

    private let mouseDown: () -> Bool
    /// The user has arranged the windows since the move began.
    private(set) var handMoved = false
    private(set) var gaveUp = false

    init(mouseDown: @escaping () -> Bool) { self.mouseDown = mouseDown }

    fileprivate enum Wait { case none, released, over }

    fileprivate func wait() async -> Wait {
        if handMoved || gaveUp { return .over }
        guard mouseDown() else { return .none }
        let deadline = ContinuousClock.now + Self.limit
        while mouseDown() {
            guard .now < deadline else { gaveUp = true; break }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return .over }
        }
        return .released
    }

    fileprivate func noteHandMove() { handMoved = true }
}

extension WindowService {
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
