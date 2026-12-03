import AppKit
import os
import TesseraCore

enum VerifyCompactTiling {
    private enum Failure: Error { case noPlan, placement, undo, rollback }

    private struct State: Sendable {
        var frames: [CGRect]
        var shifted = false
        var published: [CGRect]?
    }

    static func run() async throws {
        try await verify(count: 3)
        try await verify(count: 4)
        print("PASS: Compact groups of three and four land in exact slots with one Undo each")

        try await verify(count: 4, shiftingFirst: true)
        print("PASS: An app that lands outside its quarter rolls back the complete group before publication")
    }

    private static func verify(count: Int, shiftingFirst: Bool = false) async throws {
        let bounds = CGRect(x: 0, y: 0, width: 1800, height: 1050)
        let display = DisplayContext(
            id: DisplayID(vendor: 1, model: 2, serial: 3, uuid: nil), visibleFrame: bounds,
            range: ColumnRange(minCols: 2, maxCols: 2, defaultCols: 2, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 2, gap: 20, padding: 10))
        let before = Array([
            CGRect(x: 40, y: 420, width: 1000, height: 560), CGRect(x: 50, y: 30, width: 1010, height: 550),
            CGRect(x: 640, y: 410, width: 1050, height: 600), CGRect(x: 680, y: 40, width: 1080, height: 520)
        ].prefix(count))
        guard let goals = CompactTiling.frames(for: before, display: display) else { throw Failure.noPlan }

        let height = bounds.height
        let axBefore = before.map { CoordinateSpace.toAX($0, primaryHeight: height) }
        let axGoals = goals.map { CoordinateSpace.toAX($0, primaryHeight: height) }
        let state = OSAllocatedUnfairLock(initialState: State(frames: axBefore))
        let windows = before.indices.map { index in
            let pid = pid_t(956_000 + index)
            return WindowRef(element: AXUIElementCreateApplication(pid), pid: pid,
                             windowID: CGWindowID(index + 1), bundleID: "fixture.compact.\(index)")
        }
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [.init(number: 1, key: "compact", bounds: bounds)])
        }, workspaces: { ["compact": 1] })
        let service = WindowService(readFrame: { window in
            state.withLock { $0.frames[Int(window.windowID!) - 1] }
        }, writeFrame: { goal, window, _ in
            state.withLock {
                let index = Int(window.windowID!) - 1
                // Shift by less than the gap so the incorrect landing never overlaps a neighbour.
                let shift = shiftingFirst && index == 0 && goal == axGoals[index]
                $0.shifted = $0.shifted || shift
                $0.frames[index] = shift ? goal.offsetBy(dx: -8, dy: 0) : goal
            }
            return true
        }, mutationContext: context, fullscreen: { _ in false })

        let result = await service.moveTogether(Array(zip(windows, goals)), primaryHeight: height, duration: 0,
            undoingIfRefused: before, requiringExactLandings: true, publish: { verified, commit in
                commit.publish { claim in
                    guard claim() else { return false }
                    state.withLock { $0.published = verified }
                    return true
                }
            })
        let placed = state.withLock { $0 }
        if shiftingFirst {
            guard placed.shifted, placed.published == nil, placed.frames == axBefore,
                  result.landed.allSatisfy({ $0 == nil }), result.undoMarker == nil,
                  case .nothing = await service.undoLast() else { throw Failure.rollback }
        } else {
            guard placed.published == goals, placed.frames == axGoals, result.landed == goals.map(Optional.some),
                  let marker = result.undoMarker else { throw Failure.placement }
            guard await service.undoLast(expectedMarker: marker).restored, state.withLock({ $0.frames }) == axBefore,
                  case .nothing = await service.undoLast() else { throw Failure.undo }
        }
    }
}
