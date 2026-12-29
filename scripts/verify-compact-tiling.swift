import AppKit
import os
import TesseraCore

enum VerifyCompactTiling {
    private enum Failure: Error {
        case noPlan, undo, rollback, retryLoopNotStopped, gridFallbackFailed, rollbackTiming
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

        try await verifyJoinOverflow(action: .keepIntact, minimums: [0, 1138, 0, 0, 738, 0], expectsTiled: false)
        print("PASS: An unfittable 6-window join rolls back once and stops retrying instead of looping")
        try await verifyJoinOverflow(action: .arrangeInGrid, minimums: [0, 1138, 0, 0, 738, 0], expectsTiled: true)
        print("PASS: Arrange in a grid falls back to 3x2 when a 6-column row hits app minimum widths, with one Undo")
        try await verifyJoinOverflow(action: .arrangeInGrid, minimums: [0, 1500, 0, 0, 738, 0], expectsTiled: false)
        print("PASS: Arrange in a grid rolls back once and stops retrying when even the grid cannot fit")
        try await verifyJoinOverflow(action: .arrangeInGrid, minimums: [0, 1138, 0, 0, 738, 0],
                                     expectsTiled: true, learnedOldRow: true)
        try await verifyJoinOverflow(action: .arrangeInGrid, minimums: [0, 1500, 0, 0, 738, 0],
                                     expectsTiled: false, learnedOldRow: true)
        print("PASS: A learned six-column row falls back to today's 3x2 limit and a constrained fallback rolls back")
        try await verifyRollbackSpeed()
        print("PASS: Instant rollback restores in one write and animated rollback enters the glide before settling")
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

    @MainActor
    private static func verifyJoinOverflow(action: SplitJoinOverflowAction, minimums: [CGFloat],
                                           expectsTiled: Bool, learnedOldRow: Bool = false) async throws {
        let bounds = CGRect(x: 0, y: 0, width: 3840, height: 1080)
        var profile = DisplayProfile(columns: 6, gap: 0, padding: 0)
        if learnedOldRow {
            var limits = GroupLayoutSettings.defaults
            limits.maximumColumns = 3
            limits.maximumRows = 2
            profile.groupLayout = limits
        }
        let display = DisplayContext(
            id: DisplayID(vendor: 77, model: 88, serial: 99, uuid: nil), visibleFrame: bounds,
            range: ColumnRange(minCols: 2, maxCols: 6, defaultCols: 5, maxRows: 2, isPortrait: false),
            profile: profile)
        // Five tiled incumbents plus a sixth newcomer (System Settings at x=3102, w=738) matching the ultrawide scenario.
        let wide = max(CGFloat(1138), minimums[1])
        let rest = (3840 - wide) / 4
        let before: [CGRect] = [
            CGRect(x: 0, y: 0, width: rest, height: 1080),
            CGRect(x: rest, y: 0, width: wide, height: 1080),
            CGRect(x: rest + wide, y: 0, width: rest, height: 1080),
            CGRect(x: rest * 2 + wide, y: 0, width: rest, height: 1080),
            CGRect(x: 3102, y: 0, width: 738, height: 1080),
            CGRect(x: rest * 3 + wide, y: 0, width: rest, height: 1080),
        ]
        let newcomerIndex = 4
        let axBefore = before.map { CoordinateSpace.toAX($0, primaryHeight: bounds.height) }
        let state = OSAllocatedUnfairLock(initialState: State(frames: axBefore))
        let windows = before.indices.map { index in
            let pid = pid_t(961_000 + index)
            return WindowRef(element: AXUIElementCreateApplication(pid), pid: pid,
                             windowID: CGWindowID(200 + index), bundleID: "fixture.overflow.\(index)")
        }
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [.init(number: 1, key: display.id.storageKey, bounds: bounds)])
        }, workspaces: { [display.id.storageKey: 1] })
        let service = WindowService(readFrame: { window in
            state.withLock { $0.frames[Int(window.windowID!) - 200] }
        }, writeFrame: { goal, window, _ in
            state.withLock { s in
                let index = Int(window.windowID!) - 200
                var actual = goal
                actual.size.width = max(actual.width, minimums[index])
                s.frames[index] = actual
            }
            return true
        }, visibleWindows: { _, primaryHeight, _, _ in
            let current = state.withLock { $0.frames }
            // Newcomer frontmost, followed by the five tiled incumbents.
            let order = [newcomerIndex] + before.indices.filter { $0 != newcomerIndex }
            return order.map { (windows[$0], CoordinateSpace.fromAX(current[$0], primaryHeight: primaryHeight)) }
        }, mutationContext: context, fullscreen: { _ in false })

        let model = SettingsModel()
        model.settings.snapSeconds = 0
        model.settings.splitJoinOverflowAction = action
        if learnedOldRow {
            let key = SplitKey(Array(zip(windows, before)), on: display)
            let slots = windows.enumerated().map { index, window in
                Slot(bundleID: window.bundleID!, rect: UnitRect(x: Double(index) / 6, y: 0, width: 1.0 / 6, height: 1))
            }
            model.settings.learnedSplits = [LearnedSplit(key: key, slots: slots, updated: Date())]
        }
        let displays = DisplayService(settings: { model.settings }, displays: [display])
        let watchers = SplitWatchers(windows: service, displays: displays, model: model)
        defer { watchers.stop() }
        let incumbents = before.indices.filter { $0 != newcomerIndex }.map { windows[$0] }
        var emittedGrid: HelpEvent.GroupGrid?
        watchers.onHelpEvent = { event in emittedGrid = event.groupGrid }
        let ticket = context.capture()
        let request = SplitWatchers.JoinRequest(
            pid: windows[newcomerIndex].pid, trigger: "reopen", origin: ticket,
            known: [display.id.storageKey: incumbents], groups: [display.id.storageKey: incumbents],
            startsGroups: true, restored: false, existing: [], restoringMinimised: false, freshApp: true)
        let (look, reason) = await WindowMutationScope.$ticket.withValue(ticket) {
            await watchers.join(request)
        }
        if expectsTiled {
            guard look == .tiled, reason == "tiled",
                  emittedGrid == HelpEvent.GroupGrid(columns: 3, rows: 2, usesFullHeightSide: false) else {
                throw Failure.gridFallbackFailed
            }
            let landed = state.withLock { $0.frames }.map { CoordinateSpace.fromAX($0, primaryHeight: bounds.height) }
            guard landed.allSatisfy({ WindowService.near($0, CGRect(origin: $0.origin, size: CGSize(width: 1280, height: 540))) }),
                  GroupTiling.preservesMinimumTileSize(landed, on: display) else { throw Failure.gridFallbackFailed }
            guard await service.undoLast().restored, state.withLock({ $0.frames }) == axBefore,
                  case .nothing = await service.undoLast() else { throw Failure.undo }
        } else {
            guard look == .stopped, reason == "wontFit", state.withLock({ $0.frames }) == axBefore,
                  watchers.workspaceStore.records.isEmpty, case .nothing = await service.undoLast()
            else { throw Failure.retryLoopNotStopped }
        }
    }

    @MainActor
    private static func verifyRollbackSpeed() async throws {
        let model = SettingsModel()
        model.settings.snapSeconds = 0.25
        model.reducesMotion = { false }
        model.settings.splitInstantRollback = false
        guard model.rollbackSeconds == 0.25 else { throw Failure.rollbackTiming }
        model.settings.splitInstantRollback = true
        guard model.rollbackSeconds == 0 else { throw Failure.rollbackTiming }

        func samplesBeforeRollbackWrite(rollbackDuration: Double) async throws -> Int {
            let bounds = CGRect(x: 0, y: 0, width: 1800, height: 1050)
            let goals = [CGRect(x: 0, y: 0, width: 900, height: 1050), CGRect(x: 900, y: 0, width: 900, height: 1050)]
            let movedBefore = [CGRect(x: 200, y: 0, width: 700, height: 1050), CGRect(x: 500, y: 0, width: 1300, height: 1050)]
            let axBefore = movedBefore.map { CoordinateSpace.toAX($0, primaryHeight: bounds.height) }
            let tracker = OSAllocatedUnfairLock(initialState: (
                frames: axBefore, rollback: false, samples: 0, exactWriteSamples: Optional<Int>.none,
                leftWrites: [CGRect]()))
            let windows = movedBefore.indices.map { index in
                let pid = pid_t(962_000 + index)
                return WindowRef(element: AXUIElementCreateApplication(pid), pid: pid,
                                 windowID: CGWindowID(300 + index), bundleID: "fixture.rollback.\(index)")
            }
            let context = WindowMutationContext(topology: {
                tracker.withLock { if $0.rollback { $0.samples += 1 } }
                return WindowTopology(primary: 1, displays: [.init(number: 1, key: "rb", bounds: bounds)])
            }, workspaces: { ["rb": 1] }, fallbackInterval: .zero)
            let service = WindowService(readFrame: { w in
                tracker.withLock { $0.frames[Int(w.windowID!) - 300] }
            }, writeFrame: { goal, w, _ in
                tracker.withLock { s in
                    let i = Int(w.windowID!) - 300
                    var actual = goal
                    if i == 1 { actual.size.width = max(actual.width, 1300) }
                    s.frames[i] = actual
                    if i == 0 {
                        if s.rollback, goal == axBefore[0], s.exactWriteSamples == nil {
                            s.exactWriteSamples = s.samples
                        }
                        s.leftWrites.append(goal)
                    }
                }
                return true
            }, mutationContext: context, fullscreen: { window in
                if window.windowID == 300 {
                    tracker.withLock { $0.rollback = !$0.leftWrites.isEmpty }
                }
                return false
            })
            // Only the left window needs to move back. The right one resists the requested size and
            // is re-anchored to its original frame. An instant forward move isolates rollback.
            let result = await service.moveTogetherDetailed(
                Array(zip(windows, goals)), primaryHeight: bounds.height, duration: 0,
                rollbackDuration: rollbackDuration, gap: 0, minimumTileSize: CGSize(width: 640, height: 400),
                undoingIfRefused: movedBefore)
            let state = tracker.withLock { $0 }
            let leftGoal = CoordinateSpace.toAX(goals[0], primaryHeight: bounds.height)
            guard result.outcome == .unfitted, state.frames == axBefore,
                  state.leftWrites.first == leftGoal, state.leftWrites.last == axBefore[0],
                  rollbackDuration > 0 || state.leftWrites == [leftGoal, axBefore[0]],
                  let samples = state.exactWriteSamples else { throw Failure.rollbackTiming }
            return samples
        }
        let instant = try await samplesBeforeRollbackWrite(rollbackDuration: 0)
        let glide = try await samplesBeforeRollbackWrite(rollbackDuration: 0.12)
        // The glide loop validates topology before checking elapsed time. It either writes its first
        // frame after one sample, or takes two samples before the exact write if scheduled late.
        // Compare the total validation count up to the first exact rollback write instead of frame count.
        guard instant == 1, glide > instant else { throw Failure.rollbackTiming }
    }
}
