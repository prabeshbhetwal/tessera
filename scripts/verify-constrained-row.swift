import AppKit
import os

private final class RowFixture: Sendable {
    let windows: [WindowRef]
    let minimums: [CGFloat]
    let refusing: Int?
    private struct State {
        var frames: [CGRect]
        var clamped = Set<Int>()
    }
    private let state: OSAllocatedUnfairLock<State>

    init(frames: [CGRect], minimums: [CGFloat], refusing: Int? = nil) {
        self.minimums = minimums
        self.refusing = refusing
        state = OSAllocatedUnfairLock(initialState: State(frames: frames))
        windows = frames.indices.map { index in
            let pid = pid_t(951_000 + index)
            return WindowRef(element: AXUIElementCreateApplication(pid), pid: pid,
                             windowID: CGWindowID(index + 1), bundleID: "fixture.row.\(index)")
        }
    }

    func read(_ window: WindowRef) -> CGRect? {
        state.withLock { $0.frames[Int(window.windowID!) - 1] }
    }

    func write(_ target: CGRect, _ window: WindowRef, _ crossing: Bool) -> Bool {
        let index = Int(window.windowID!) - 1
        guard index != refusing else { return false }
        state.withLock { state in
            var frame = target
            if frame.width < minimums[index] {
                state.clamped.insert(index)
                frame.size.width = minimums[index]
            }
            state.frames[index] = frame
        }
        return true
    }

    var frames: [CGRect] { state.withLock { $0.frames } }
    var clamped: Set<Int> { state.withLock { $0.clamped } }

    func service(width: CGFloat) -> WindowService {
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [
                .init(number: 1, key: "row", bounds: CGRect(x: 0, y: 0, width: width, height: 1050))
            ])
        }, workspaces: { ["row": 1] })
        return WindowService(readFrame: read, writeFrame: write, mutationContext: context, fullscreen: { _ in false })
    }
}

enum VerifyConstrainedRow {
    private enum Failure: Error {
        case rowDidNotFit, undoDidNotRestore, incumbentRefusalLeftPartialJoin, supersededJoin, latePublication
    }

    static func run() async throws {
        // Five columns on the reported display. Two neighbours exceed their requested column widths.
        try await fit(width: 3840, minimums: [0, 900, 810, 0, 0], expectedClamps: [1, 2])
        print("PASS: Two adjacent minimum widths share a complete row and one Undo")

        // The second app accepts its original 600 points. Only its neighbour's 800-point minimum
        // reveals that it cannot give up the 200 points needed on the first correction.
        try await fit(width: 1800, minimums: [800, 560, 0], expectedClamps: [0, 1])
        print("PASS: A follower reaching its minimum during correction still leaves a complete row")

        try await refusingIncumbent()
        print("PASS: A refusing incumbent rolls the join back and preserves the preceding Undo step")

        try await changedIncumbent()
        print("PASS: A join discovered before a newer move leaves the new position and its Undo intact")

        try await publicationInvalidated(byUndo: false)
        try await publicationInvalidated(byUndo: true)
        print("PASS: Newer placement and Undo both invalidate a pending group publication")
    }

    private static func fit(width: CGFloat, minimums: [CGFloat], expectedClamps: Set<Int>) async throws {
        let column = width / CGFloat(minimums.count)
        let goals = minimums.indices.map { rect(x: CGFloat($0) * column, width: column) }
        let before = minimums.indices.map { rect(x: CGFloat($0) * 100, width: max(column, minimums[$0]) + 40) }
        let fixture = RowFixture(frames: before, minimums: minimums)
        let service = fixture.service(width: width)
        let result = await service.moveTogether(Array(zip(fixture.windows, goals)), primaryHeight: 1050, duration: 0,
                                                gap: 0, retrying: [minimums.count - 1], undoingIfRefused: before)
        let actual = fixture.frames
        guard result.landed == actual.map(Optional.some), result.undoMarker != nil,
              fixture.clamped == expectedClamps, actual.first?.minX == 0, actual.last?.maxX == width,
              zip(actual, actual.dropFirst()).allSatisfy({ $0.maxX == $1.minX }),
              zip(actual, minimums).allSatisfy({ $0.width >= $1 }) else { throw Failure.rowDidNotFit }
        guard await service.undoLast().restored, fixture.frames == before,
              case .nothing = await service.undoLast() else { throw Failure.undoDidNotRestore }
    }

    private static func refusingIncumbent() async throws {
        let original = [rect(x: 0, width: 840), rect(x: 840, width: 960), rect(x: 450, width: 800)]
        let fixture = RowFixture(frames: original, minimums: [0, 0, 0], refusing: 1)
        let service = fixture.service(width: 1800)
        let previous = rect(x: 50, width: 790)
        guard case .applied = await service.apply(previous, to: fixture.windows[0], primaryHeight: 1050,
                                                 crossingDisplays: false) else { throw Failure.undoDidNotRestore }
        let beforeJoin = fixture.frames
        let goals = fixture.windows.indices.map { rect(x: CGFloat($0) * 600, width: 600) }
        let result = await service.moveTogether(Array(zip(fixture.windows, goals)), primaryHeight: 1050, duration: 0,
                                                gap: 0, retrying: [2], undoingIfRefused: beforeJoin)
        guard result.landed.allSatisfy({ $0 == nil }), result.undoMarker == nil,
              fixture.frames == beforeJoin else { throw Failure.incumbentRefusalLeftPartialJoin }
        guard await service.undoLast().restored, fixture.frames == original,
              case .nothing = await service.undoLast() else { throw Failure.undoDidNotRestore }
    }

    private static func rect(x: CGFloat, width: CGFloat) -> CGRect {
        CGRect(x: x, y: 0, width: width, height: 1050)
    }

    private static func changedIncumbent() async throws {
        let original = [rect(x: 0, width: 600), rect(x: 600, width: 1200), rect(x: 500, width: 700)]
        let fixture = RowFixture(frames: original, minimums: [0, 0, 0])
        let service = fixture.service(width: 1800)
        // The join saw the incumbent already at its goal. A newer command moves it while discovery finishes.
        let adjusted = rect(x: 40, width: 500)
        guard case .applied = await service.apply(adjusted, to: fixture.windows[0], primaryHeight: 1050,
                                                 crossingDisplays: false) else { throw Failure.supersededJoin }
        let expected = fixture.frames
        let goals = fixture.windows.indices.map { rect(x: CGFloat($0) * 600, width: 600) }
        let recovery = await service.moveTogether(Array(zip(fixture.windows, goals)), primaryHeight: 1050, duration: 0,
                                                  gap: 0, expectedFrames: original)
        guard recovery.landed.allSatisfy({ $0 == nil }), recovery.undoMarker == nil,
              fixture.frames == expected else { throw Failure.supersededJoin }
        let result = await service.moveTogether(Array(zip(fixture.windows, goals)), primaryHeight: 1050, duration: 0,
                                                gap: 0, retrying: [2], undoingIfRefused: original)
        guard result.landed.allSatisfy({ $0 == nil }), result.undoMarker == nil, fixture.frames == expected,
              await service.undoLast().restored, fixture.frames == original,
              case .nothing = await service.undoLast() else { throw Failure.supersededJoin }
    }

    private static func publicationInvalidated(byUndo: Bool) async throws {
        let initial = rect(x: 0, width: 800), target = rect(x: 200, width: 600), newer = rect(x: 240, width: 600)
        let fixture = RowFixture(frames: [initial], minimums: [0])
        let service = fixture.service(width: 1800), window = fixture.windows[0]
        let result = await service.moveTogether([(window, target)], primaryHeight: 1050, duration: 0,
            undoingIfRefused: [initial], publish: { _, commit in
                if byUndo {
                    _ = await service.undoLast()
                } else {
                    _ = await service.apply(newer, to: window, primaryHeight: 1050, crossingDisplays: false)
                    _ = await service.apply(target, to: window, primaryHeight: 1050, crossingDisplays: false)
                }
                commit.publish { claim in claim() }
            })
        guard result.landed == [nil], fixture.frames == [byUndo ? initial : target] else { throw Failure.latePublication }
        if !byUndo {
            guard await service.undoLast().restored, fixture.frames == [newer] else { throw Failure.undoDidNotRestore }
        }
    }
}
