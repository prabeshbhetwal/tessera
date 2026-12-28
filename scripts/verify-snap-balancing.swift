import AppKit
import os
import TesseraCore

enum VerifySnapBalancing {
    private enum Failure: Error {
        case cornerExpand, cornerRestore, staleGappedRestore, screenshotRecovery
        case neverAutoTile, openCornerJoin, pinnedRollback, focusPause, preflightVsCancel, followers
    }

    @MainActor static func run() async throws {
        try await verifyCornerCloseModes()
        try await verifyScreenshotStrandedRecovery()
        try await verifyNeverAutoTile()
        try await verifyOpenCornerAutoJoin()
        try await verifyPinnedNeighbourRollback()
        try await verifyConstrainedSnapPreservesPeerMinimum()
        try await verifyPreflightRefusalVsUndoCancellation()
        try await verifySnapNamesWindowsOnBothDisplays()
        try await verifyFocusPause()
    }

    /// Closing a stacked corner obeys `splitCornerCloseAction` (expand partner vs restore full saved split)
    /// and ignores stale gapped saved splits so empty corners never come back.
    @MainActor private static func verifyCornerCloseModes() async throws {
        let usable = ClosePriorityFixture.usable // 3840 × 1000
        let left = CGRect(x: 0, y: 0, width: 1280, height: 1000)
        let mid = CGRect(x: 1280, y: 0, width: 1280, height: 1000)
        let topRight = CGRect(x: 2560, y: 500, width: 1280, height: 500)
        let bottomRight = CGRect(x: 2560, y: 0, width: 1280, height: 500)
        let fullRight = CGRect(x: 2560, y: 0, width: 1280, height: 1000)

        func run(action: SplitCornerCloseAction, saved: LearnedSplit?,
                 expected: [(Int, CGRect)], failure: Failure) async throws {
            let fixture = ClosePriorityFixture([
                ("fixture.a", left), ("fixture.b", mid), ("fixture.c", topRight), ("fixture.d", bottomRight),
            ], frontToBack: [3, 2, 1, 0], usable: usable)
            let (watchers, model, display) = VerifyClosePriority.setup(fixture)
            defer { watchers.stop() }
            model.settings.splitCornerCloseAction = action
            if let saved { model.settings.learnedSplits = [saved] }
            let key = display.id.storageKey
            watchers.watch(fixture.visible(), display: display)

            fixture.remove(3)
            watchers.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[3].element)
            try await wait(for: failure) {
                let live = fixture.visible()
                guard watchers.pendingFills[key] == nil, watchers.watchers[key]?.watches(live) == true,
                      live.count == expected.count else { return false }
                return expected.allSatisfy { idx, goal in
                    live.first(where: { $0.window == fixture.windows[idx] })
                        .map { WindowService.matches($0.frame, goal) } ?? false
                }
            }
        }

        let displayKey = DisplayID(vendor: 71, model: 72, serial: 73, uuid: nil).storageKey
        let fullSaved = VerifyClosePriority.split(["fixture.a", "fixture.b", "fixture.c"],
                                                  widths: [1600, 1120, 1120], updated: 1, display: displayKey)
        try await run(action: .expandPartner, saved: fullSaved,
                      expected: [(0, left), (1, mid), (2, fullRight)], failure: .cornerExpand)
        try await run(action: .restoreSplit, saved: fullSaved,
                      expected: [(0, VerifyClosePriority.rect(0, 1600)),
                                 (1, VerifyClosePriority.rect(1600, 1120)),
                                 (2, VerifyClosePriority.rect(2720, 1120))], failure: .cornerRestore)

        // Stale gapped split (~70% coverage with empty lower-right corner) must be rejected even under `.restoreSplit`.
        let staleGapped = LearnedSplit(
            key: SplitKey(display: displayKey, bundleIDs: ["fixture.a", "fixture.b", "fixture.c"]),
            slots: [
                Slot(bundleID: "fixture.a", rect: UnitRect(left, in: usable)),
                Slot(bundleID: "fixture.b", rect: UnitRect(mid, in: usable)),
                Slot(bundleID: "fixture.c", rect: UnitRect(CGRect(x: 2560, y: 500, width: 640, height: 500), in: usable)),
            ],
            updated: Date(timeIntervalSinceReferenceDate: 2))
        try await run(action: .restoreSplit, saved: staleGapped,
                      expected: [(0, left), (1, mid), (2, fullRight)], failure: .staleGappedRestore)
        print("PASS: Corner close obeys expand-partner vs restore-split and ignores stale gapped saved splits")
    }

    /// Closing a middle column beside a stranded half-height corner eliminates both the middle gap and empty corner.
    @MainActor private static func verifyScreenshotStrandedRecovery() async throws {
        let usable = ClosePriorityFixture.usable // 3840 × 1000
        let fixture = ClosePriorityFixture([
            ("fixture.chat", CGRect(x: 0, y: 0, width: 960, height: 1000)),
            ("fixture.video", CGRect(x: 960, y: 0, width: 960, height: 1000)),
            ("fixture.closing", CGRect(x: 1920, y: 0, width: 640, height: 1000)),
            ("fixture.browser", CGRect(x: 2560, y: 500, width: 640, height: 500)),
            ("fixture.notes", CGRect(x: 3200, y: 0, width: 640, height: 1000)),
        ], frontToBack: [2, 3, 1, 0, 4], usable: usable)
        let (watchers, _, display) = VerifyClosePriority.setup(fixture)
        defer { watchers.stop() }
        let key = display.id.storageKey
        watchers.watch(fixture.visible(), display: display)

        fixture.remove(2)
        watchers.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[2].element)
        try await wait(for: .screenshotRecovery) {
            let live = fixture.visible().sorted { $0.frame.minX < $1.frame.minX }
            guard watchers.pendingFills[key] == nil, live.count == 4 else { return false }
            let allFullHeight = live.allSatisfy { abs($0.frame.height - usable.height) <= 2 }
            let coversWidth = abs((live.first?.frame.minX ?? -99) - usable.minX) <= 2
                && abs((live.last?.frame.maxX ?? -99) - usable.maxX) <= 2
                && zip(live, live.dropFirst()).allSatisfy { abs($0.frame.maxX - $1.frame.minX) <= 2 }
            return allFullHeight && coversWidth
        }
        print("PASS: Closing beside a stranded half-height corner eliminates both the gap and the empty corner")
    }

    /// Apps in "Never auto-tile" stay untouched by auto-join and watchers while remaining enabled for manual snaps.
    @MainActor private static func verifyNeverAutoTile() async throws {
        let usable = ClosePriorityFixture.usable
        let fixture = ClosePriorityFixture([
            ("fixture.left", CGRect(x: 0, y: 0, width: 1920, height: 1000)),
            ("fixture.right", CGRect(x: 1920, y: 0, width: 1920, height: 1000)),
            ("com.wispr.flow", CGRect(x: 1400, y: 300, width: 600, height: 420)),
        ], frontToBack: [2, 0, 1], usable: usable)
        let model = SettingsModel()
        model.settings.snapSeconds = 0
        model.settings.autoTileExcludedBundleIDs = ["com.wispr.flow"]
        guard model.settings.tilingExcludedBundleIDs.contains("com.wispr.flow"),
              !model.settings.excludedBundleIDs.contains("com.wispr.flow") else { throw Failure.neverAutoTile }

        let display = DisplayContext(
            id: DisplayID(vendor: 71, model: 72, serial: 73, uuid: nil), visibleFrame: usable,
            range: ColumnRange(minCols: 2, maxCols: 6, defaultCols: 5, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 5, gap: 0, padding: 0))
        let key = display.id.storageKey
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [.init(number: 1, key: key, bounds: display.frame)])
        }, workspaces: { [key: 1] })
        let service = WindowService(readFrame: fixture.read, writeFrame: fixture.write,
                                    visibleWindows: { _, _, excluding, retaining in
                                        fixture.visible(retaining: retaining).filter { entry in
                                            !(entry.window.bundleID.map(excluding.contains) ?? false)
                                        }
                                    }, removalKind: fixture.removal, mutationContext: context)
        let displays = DisplayService(settings: { model.settings }, displays: [display])
        let watchers = SplitWatchers(windows: service, displays: displays, model: model)
        defer { watchers.stop() }
        let baseGroup = [(fixture.windows[0], CGRect(x: 0, y: 0, width: 1920, height: 1000)),
                         (fixture.windows[1], CGRect(x: 1920, y: 0, width: 1920, height: 1000))]
        watchers.watch(baseGroup, display: display)

        let ticket = context.capture()
        let request = SplitWatchers.JoinRequest(
            pid: fixture.windows[2].pid, trigger: "test", origin: ticket,
            known: [key: [fixture.windows[0], fixture.windows[1]]],
            groups: [key: [fixture.windows[0], fixture.windows[1]]],
            startsGroups: false, restored: false, existing: [], restoringMinimised: false,
            freshApp: true, holds: false, settles: false, waiting: nil, lastAttempt: true, displaysOnly: [key])
        let (look, _) = await watchers.join(request)
        guard case .notFound = look, fixture.state.withLock({ $0.writes.isEmpty }) else { throw Failure.neverAutoTile }

        // Adding a currently watched app to auto-tile exclusions stops watching it cleanly.
        watchers.excludeFromAutoTiling("fixture.right")
        guard watchers.watchers[key]?.watched.contains(fixture.windows[1]) != true else { throw Failure.neverAutoTile }
        print("PASS: Never auto-tile keeps excluded apps untouched by auto-join and drops them from watchers")
    }

    /// Opening a 3rd app on a 2-window open-corner display slots directly into the open corner and emits `onAutoTiled`.
    @MainActor private static func verifyOpenCornerAutoJoin() async throws {
        let usable = CGRect(x: 0, y: 0, width: 2000, height: 1000)
        let leftFull = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let topRight = CGRect(x: 1000, y: 500, width: 1000, height: 500)
        let bottomRight = CGRect(x: 1000, y: 0, width: 1000, height: 500)
        let fixture = ClosePriorityFixture([
            ("fixture.left", leftFull), ("fixture.topRight", topRight), ("fixture.newcomer", CGRect(x: 400, y: 200, width: 700, height: 500)),
        ], frontToBack: [2, 0, 1], usable: usable)
        let model = SettingsModel()
        model.settings.snapSeconds = 0
        let display = DisplayContext(
            id: DisplayID(vendor: 81, model: 82, serial: 83, uuid: nil), visibleFrame: usable,
            range: ColumnRange(minCols: 2, maxCols: 3, defaultCols: 2, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 2, gap: 0, padding: 0))
        let key = display.id.storageKey
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [.init(number: 1, key: key, bounds: display.frame)])
        }, workspaces: { [key: 1] })
        let service = WindowService(readFrame: fixture.read, writeFrame: fixture.write,
                                    visibleWindows: { _, _, _, retaining in fixture.visible(retaining: retaining) },
                                    removalKind: fixture.removal, mutationContext: context)
        let displays = DisplayService(settings: { model.settings }, displays: [display])
        let watchers = SplitWatchers(windows: service, displays: displays, model: model)
        defer { watchers.stop() }
        var notifiedBundle: String?
        var notifiedMarker: Int?
        watchers.onAutoTiled = { bundleID, _, marker in notifiedBundle = bundleID; notifiedMarker = marker }
        watchers.watch([(fixture.windows[0], leftFull), (fixture.windows[1], topRight)], display: display)

        let ticket = context.capture()
        let request = SplitWatchers.JoinRequest(
            pid: fixture.windows[2].pid, trigger: "test", origin: ticket,
            known: [key: [fixture.windows[0], fixture.windows[1]]],
            groups: [key: [fixture.windows[0], fixture.windows[1]]],
            startsGroups: false, restored: false, existing: [], restoringMinimised: false,
            freshApp: true, holds: false, settles: false, waiting: nil, lastAttempt: true, displaysOnly: [key])
        let (look, _) = await watchers.join(request)
        guard case .tiled = look, notifiedBundle == "fixture.newcomer", notifiedMarker != nil else {
            throw Failure.openCornerJoin
        }
        let landed = fixture.visible()
        let ok = landed.first(where: { $0.window == fixture.windows[0] }).map { WindowService.matches($0.frame, leftFull) } == true
            && landed.first(where: { $0.window == fixture.windows[1] }).map { WindowService.matches($0.frame, topRight) } == true
            && landed.first(where: { $0.window == fixture.windows[2] }).map { WindowService.matches($0.frame, bottomRight) } == true
        guard ok else { throw Failure.openCornerJoin }
        print("PASS: A 3rd window joins directly into an open corner without reshuffling and notifies onAutoTiled")
    }

    /// When a neighbour refuses its rebalanced width, the user's snapped target stays pinned while neighbours roll back.
    @MainActor private static func verifyPinnedNeighbourRollback() async throws {
        let usable = CGRect(x: 0, y: 0, width: 2000, height: 1000)
        let beforeA = CGRect(x: 0, y: 0, width: 500, height: 1000)
        let beforeB = CGRect(x: 500, y: 0, width: 1500, height: 1000)
        let goalA = CGRect(x: 1000, y: 500, width: 1000, height: 500)
        let goalB = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        // Neighbour B enforces a 1500 pt minimum width so it overlaps goalA when moved to x=0.
        let fixture = ClosePriorityFixture([("fixture.a", beforeA), ("fixture.b", beforeB)],
                                           frontToBack: [0, 1], minimumWidths: [1: 1500], usable: usable)
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [.init(number: 1, key: "pin", bounds: usable)])
        }, workspaces: { ["pin": 1] })
        let service = WindowService(readFrame: fixture.read, writeFrame: fixture.write, mutationContext: context)

        let result = await service.moveTogetherDetailed(
            [(fixture.windows[0], goalA), (fixture.windows[1], goalB)],
            primaryHeight: usable.height, duration: 0, rollbackDuration: 0, gap: 0,
            undoingIfRefused: [beforeA, beforeB], pinnedIndices: [0], rollbackNeighboursOnly: true)
        let actualA = fixture.read(fixture.windows[0]).map { CoordinateSpace.fromAX($0, primaryHeight: usable.height) }
        let actualB = fixture.read(fixture.windows[1]).map { CoordinateSpace.fromAX($0, primaryHeight: usable.height) }
        guard result.outcome == .unfitted, result.landed[0].map({ WindowService.matches($0, goalA) }) == true,
              result.landed[1] == nil, actualA.map({ WindowService.matches($0, goalA) }) == true,
              actualB.map({ WindowService.matches($0, beforeB) }) == true else { throw Failure.pinnedRollback }

        let undone = await service.undoLast()
        let restoredA = fixture.read(fixture.windows[0]).map { CoordinateSpace.fromAX($0, primaryHeight: usable.height) }
        guard undone.restored, restoredA.map({ WindowService.matches($0, beforeA) }) == true else { throw Failure.pinnedRollback }
        print("PASS: Pinned neighbour rollback keeps the snapped target in place and remains undoable")
    }

    @MainActor private static func verifyConstrainedSnapPreservesPeerMinimum() async throws {
        let usable = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let beforeA = CGRect(x: 0, y: 50, width: 1100, height: 900)
        let beforeB = CGRect(x: 700, y: 0, width: 900, height: 900)
        let goalA = CGRect(x: 0, y: 0, width: 800, height: 1000)
        let goalB = CGRect(x: 800, y: 0, width: 800, height: 1000)
        let fixture = ClosePriorityFixture([("fixture.a", beforeA), ("fixture.b", beforeB)],
                                           frontToBack: [0, 1], minimumWidths: [0: 1100], usable: usable)
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [.init(number: 1, key: "pin", bounds: usable)])
        }, workspaces: { ["pin": 1] })
        let service = WindowService(readFrame: fixture.read, writeFrame: fixture.write, mutationContext: context)
        let result = await service.moveTogetherDetailed(
            [(fixture.windows[0], goalA), (fixture.windows[1], goalB)], primaryHeight: 1000,
            duration: 0, rollbackDuration: 0, gap: 0, undoingIfRefused: [beforeA, beforeB],
            pinnedIndices: [0], rollbackNeighboursOnly: true,
            minimumTileSizes: [1: CGSize(width: 640, height: 400)])
        let actualB = fixture.read(fixture.windows[1]).map { CoordinateSpace.fromAX($0, primaryHeight: 1000) }
        guard result.outcome == .unfitted, result.landed[0]?.width == 1100, result.landed[1] == nil,
              actualB == beforeB, result.undoMarker != nil else { throw Failure.pinnedRollback }
        print("PASS: A constrained snap preserves the pinned target and rolls back a peer below its configured minimum")
    }

    /// Preflight refusal (shifted or in-flight peer) returns `.preflightRefused`, whereas Undo cancelling an active
    /// batch returns `.cancelled` so balanced-snap fallback never reverses an explicit Undo.
    @MainActor private static func verifyPreflightRefusalVsUndoCancellation() async throws {
        let usable = CGRect(x: 0, y: 0, width: 2000, height: 1000)
        let beforeA = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let beforeB = CGRect(x: 1000, y: 0, width: 1000, height: 1000)
        let goalA = CGRect(x: 0, y: 0, width: 600, height: 1000)
        let goalB = CGRect(x: 600, y: 0, width: 1400, height: 1000)

        let preflightFixture = ClosePriorityFixture([("fixture.a", beforeA), ("fixture.b", beforeB)],
                                                    frontToBack: [0, 1], usable: usable)
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [.init(number: 1, key: "preflight", bounds: usable)])
        }, workspaces: { ["preflight": 1] })
        let service = WindowService(readFrame: preflightFixture.read, writeFrame: preflightFixture.write, mutationContext: context)

        // 1. Shifted neighbour fails preflight before any batch starts.
        let staleBeforeB = CGRect(x: 900, y: 0, width: 1100, height: 1000)
        let shifted = await service.moveTogetherDetailed(
            [(preflightFixture.windows[0], goalA), (preflightFixture.windows[1], goalB)],
            primaryHeight: usable.height, duration: 0, rollbackDuration: 0, gap: 0,
            undoingIfRefused: [beforeA, staleBeforeB], pinnedIndices: [0], rollbackNeighboursOnly: true)
        guard shifted.outcome == .preflightRefused, shifted.landed == [nil, nil], shifted.undoMarker == nil,
              preflightFixture.state.withLock({ $0.writes.isEmpty }) else { throw Failure.preflightVsCancel }

        // 2. Undo cancelling an in-flight batch returns `.cancelled`, never `.preflightRefused`.
        let undoFixture = ClosePriorityFixture([("fixture.a", beforeA), ("fixture.b", beforeB)],
                                               frontToBack: [0, 1], usable: usable)
        let undoService = WindowService(readFrame: undoFixture.read, writeFrame: undoFixture.write, mutationContext: context)
        let moving = Task {
            await undoService.moveTogetherDetailed(
                [(undoFixture.windows[0], goalA), (undoFixture.windows[1], goalB)],
                primaryHeight: usable.height, duration: 0.45, rollbackDuration: 0, gap: 0,
                undoingIfRefused: [beforeA, beforeB], pinnedIndices: [0], rollbackNeighboursOnly: true)
        }
        try await wait(for: .preflightVsCancel) { undoFixture.state.withLock { !$0.writes.isEmpty } }
        let undone = await undoService.undoLast()
        let result = await moving.value
        let restoredA = undoFixture.read(undoFixture.windows[0]).map { CoordinateSpace.fromAX($0, primaryHeight: usable.height) }
        let restoredB = undoFixture.read(undoFixture.windows[1]).map { CoordinateSpace.fromAX($0, primaryHeight: usable.height) }
        guard undone.restored, result.outcome == .cancelled, result.landed == [nil, nil], result.undoMarker == nil,
              restoredA.map({ WindowService.matches($0, beforeA) }) == true,
              restoredB.map({ WindowService.matches($0, beforeB) }) == true else { throw Failure.preflightVsCancel }
        print("PASS: Group move distinguishes preflight refusal (.preflightRefused) from Undo cancellation (.cancelled)")
    }

    /// A snap to another display names the window fitted beside it there and the one that filled the space it left.
    @MainActor private static func verifySnapNamesWindowsOnBothDisplays() async throws {
        let left = CGRect(x: 0, y: 0, width: 2000, height: 1000), right = left.offsetBy(dx: 2000, dy: 0)
        let displays = [left, right].enumerated().map { index, frame in
            DisplayContext(id: DisplayID(vendor: 1, model: 1, serial: UInt32(index), uuid: "snap-\(index)"), visibleFrame: frame,
                           range: ColumnRange(minCols: 1, maxCols: 4, defaultCols: 4, maxRows: 2, isPortrait: false),
                           profile: DisplayProfile(columns: 4))
        }
        let halves = [left, right].map { $0.divided(atDistance: 1000, from: .minXEdge) }
        // 0 leaves the left display for the right one, where 1 makes room and 3 already fits; 2 fills the left display.
        let before = [halves[0].slice, right, halves[0].remainder, CGRect(x: 3500, y: 0, width: 500, height: 1000)]
        let goals = [halves[1].slice, CGRect(x: 3000, y: 0, width: 500, height: 1000), left, before[3]]
        let fixture = ClosePriorityFixture(before.enumerated().map { ("fixture.\($0)", $1) }, frontToBack: [0, 1, 2, 3],
                                           usable: left.union(right))
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [.init(number: 1, key: "left", bounds: left), .init(number: 2, key: "right", bounds: right)])
        }, workspaces: { ["left": 1, "right": 2] })
        let service = WindowService(readFrame: fixture.read, writeFrame: fixture.write, mutationContext: context)
        let moves = zip(fixture.windows, goals).map { (window: $0, goal: $1) }
        let result = await service.moveTogetherDetailed(moves, primaryHeight: 1000, duration: 0, rollbackDuration: 0, gap: nil,
                                                        undoingIfRefused: before, pinnedIndices: [0], rollbackNeighboursOnly: true)
        let followers = SnapFollowers(moves, before: before, result: result)
        let cycle = HelpEvent.CycleStep(name: "Halves", step: 2, count: 3)
        func event(_ window: WindowRef) -> HelpEvent? {
            HelpEvent.snapped(window, landed: goals[0], followers: followers, cycle: cycle, source: .hotkey, displays: displays)
        }
        guard result.outcome == .landed, followers?.moved.map(\.window) == [fixture.windows[1], fixture.windows[2]],
              case let .snapped(_, frame, neighbours, filled, step) = event(fixture.windows[0])?.kind,
              frame == goals[0], neighbours.count == 1, filled.count == 1, step == cycle,
              event(fixture.windows[0])?.frames == [goals[0], goals[1]],
              // Another window's snap never borrows them.
              case let .snapped(_, _, others, none, _) = event(fixture.windows[3])?.kind, others.isEmpty, none.isEmpty
        else { throw Failure.followers }
        print("PASS: A cross-display snap names the windows moved on both displays, and its cycle step")
    }

    /// Focus moves (`Maximize` / `Center`) pause auto-recovery without losing the watched cohort.
    @MainActor private static func verifyFocusPause() async throws {
        let usable = ClosePriorityFixture.usable
        let fixture = ClosePriorityFixture([
            ("fixture.a", CGRect(x: 0, y: 0, width: 1920, height: 1000)),
            ("fixture.b", CGRect(x: 1920, y: 0, width: 1920, height: 1000)),
        ], frontToBack: [0, 1], usable: usable)
        let (watchers, _, display) = VerifyClosePriority.setup(fixture)
        defer { watchers.stop() }
        let key = display.id.storageKey
        watchers.watch(fixture.visible(), display: display)
        let ticket = watchers.windows.mutationContext.capture()
        watchers.pauseForFocus(on: key, ticket: ticket)
        let origin = watchers.workspaceKey(key, ticket: ticket)
        let cohort = watchers.activeManagedCohort(on: key, ticket: ticket)
        guard watchers.workspaceStore[origin]?.focusPaused == true, cohort?.count == 2 else { throw Failure.focusPause }
        print("PASS: Focus moves pause the background group while retaining its cohort for rebalancing")
    }

    @MainActor private static func wait(for failure: Failure, until condition: () throws -> Bool) async throws {
        for _ in 0..<80 {
            if try condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw failure
    }
}
