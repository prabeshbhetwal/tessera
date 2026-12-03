import AppKit
import os
import TesseraCore

enum VerifyCompactTiling {
    private enum Failure: Error {
        case noPlan, undo, rollback
        case placement(count: Int, reason: String)
    }
    private enum Constraint: Equatable, Sendable { case shifted, minimumWidth, largerButFits }

    private struct State: Sendable {
        var frames: [CGRect]
        var constrained = false
        var published: [CGRect]?
    }

    static func run() async throws {
        for count in [3, 4, 6, 9] {
            try await verify(count: count)
            print("PASS: \(count)-window group lands in its planned grid with one Undo")
        }

        try await verify(count: 4, constraint: .shifted)
        print("PASS: An app that lands outside its quarter rolls back the complete group before publication")
        try await verify(count: 2, constraint: .minimumWidth)
        print("PASS: A line that would shrink a neighbouring tile below its minimum rolls back")
        try await verify(count: 3, constraint: .largerButFits)
        print("PASS: A constrained line reallocates space while keeping each tile at its configured minimum")
    }

    private static func verify(count: Int, constraint: Constraint? = nil) async throws {
        let large = count > 4 || constraint == .largerButFits
        let bounds = !large ? CGRect(x: 0, y: 0, width: 1800, height: 1050)
            : CGRect(x: 0, y: 0, width: 2060, height: 1280)
        let display = DisplayContext(
            id: DisplayID(vendor: 1, model: 2, serial: 3, uuid: nil), visibleFrame: bounds,
            range: ColumnRange(minCols: 2, maxCols: 2, defaultCols: 2, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 2, gap: 20, padding: 10))
        let before: [CGRect] = (0..<count).map { index in
            let x = CGFloat(40 + (index % 3) * 285)
            let y = CGFloat(50 + (index / 3) * 205)
            let width: CGFloat = index == 0 && constraint == .minimumWidth ? 1300 : 1000
            return CGRect(x: x, y: y, width: width, height: 560)
        }
        guard let plan = GroupTiling.plan(for: before, display: display), plan.isGrid == (count > 2 && constraint != .largerButFits)
        else { throw Failure.noPlan }
        let goals = plan.frames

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
                var actual = goal
                if index == 0, constraint == .shifted, goal == axGoals[index] {
                    actual = goal.offsetBy(dx: -8, dy: 0)
                } else if index == 0, constraint == .minimumWidth {
                    actual.size.width = max(actual.width, 1300)
                } else if index == 0, constraint == .largerButFits {
                    actual.size.width = max(actual.width, 710)
                }
                $0.constrained = $0.constrained || actual != goal
                $0.frames[index] = actual
            }
            return true
        }, mutationContext: context, fullscreen: { _ in false })

        let result = await service.moveTogether(Array(zip(windows, goals)), primaryHeight: height, duration: 0,
            gap: plan.isGrid ? nil : display.profile.gap,
            minimumTileSize: GroupTiling.minimumTileSize(on: display), undoingIfRefused: before,
            requiringExactLandings: plan.isGrid, publish: { verified, commit in
                commit.publish { claim in
                    guard GroupTiling.preservesMinimumTileSize(verified, on: display), claim() else { return false }
                    state.withLock { $0.published = verified }
                    return true
                }
            })
        let placed = state.withLock { $0 }
        if constraint == .minimumWidth || constraint == .shifted {
            guard placed.constrained, placed.published == nil, placed.frames == axBefore,
                  result.landed.allSatisfy({ $0 == nil }), result.undoMarker == nil,
                  case .nothing = await service.undoLast() else { throw Failure.rollback }
            return
        }
        guard let published = placed.published, let marker = result.undoMarker,
              result.landed == published.map({ Optional<CGRect>.some($0) }) else {
            throw Failure.placement(count: count, reason: "No verified publication or Undo marker: \(result)")
        }
        if constraint == .largerButFits {
            guard placed.constrained, published[0].width == 710,
                  GroupTiling.preservesMinimumTileSize(published, on: display, tolerance: 0),
                  WindowService.unfittedIndices(goals: goals, landed: result.landed).isEmpty
            else { throw Failure.placement(count: count, reason: "The constrained line did not fit: \(published)") }
        } else {
            // The same edge tolerance the production transaction uses, including AX coordinate round-trips.
            let exact = WindowService.unfittedIndices(goals: goals, landed: result.landed, exact: true).isEmpty
            let verifiedWrites = zip(placed.frames, axGoals).allSatisfy { WindowService.near($0, $1) }
            guard exact, verifiedWrites else {
                throw Failure.placement(count: count, reason: "Actual \(published), planned \(goals)")
            }
        }
        guard await service.undoLast(expectedMarker: marker).restored, state.withLock({ $0.frames }) == axBefore,
              case .nothing = await service.undoLast() else { throw Failure.undo }
    }
}
