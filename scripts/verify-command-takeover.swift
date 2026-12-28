import AppKit
import os
import TesseraCore

/// What history, results and tickets say once a newer command has taken over (second review of PRO-175). Each check
/// holds the older command at a `Gate`, so the order never depends on timing.
enum VerifyCommandTakeover {
    private typealias Fixture = ExecutorFixture

    @MainActor static func run() async throws {
        let checks = CheckList()
        await undoThatNeverWroteKeepsItsStep(checks)
        await undoneTileKeepsTheWindowItMissed(checks)
        await interruptedUndoKeepsWhatElseTheTileDid(checks)
        await stoppedGlideGoesBackToItsStart(checks)
        await spaceChangeDuringTheLastWait(checks)
        await newerMoveOfTheSameWindow(checks)
        await newerMoveOnTheSameDisplay(checks)
        await calledOffTileWithAStaleScan(checks)
        await tileOvertakenWhileScanning(checks)
        await undoneBeforeTheTileReports(checks)
        try checks.finish()
    }

    // MARK: - What history records

    /// Window `index`'s app is busy: whatever it is sent waits at `gate`.
    @MainActor private static func busy(_ fixture: Fixture, _ index: Int, _ gate: Gate) async {
        gate.arm()
        FrameWriteLane.queue(for: fixture.windows.windows[index].pid).async { gate.pass() }
        await gate.waitUntilHolding()
    }

    @MainActor private static func move(_ fixture: Fixture, _ index: Int, _ x: CGFloat, batch: Int? = nil,
                                        duration: Double = 0) async -> ApplyResult {
        await fixture.service.apply(Fixture.rect(x, 800), to: fixture.windows.windows[index], primaryHeight: 1000,
                                    crossingDisplays: false, duration: duration, batch: batch)
    }

    /// Undoes while window 0's app is busy, moves that window to 1500 before the restore can write, then lets both go.
    @MainActor private static func overtakeUndo(_ fixture: Fixture, _ gate: Gate) async -> (undo: UndoOutcome, snap: ApplyResult) {
        let service = fixture.service, key = WindowService.key(for: fixture.windows.windows[0])
        let before = await service.generations[key]
        let undo = Task { await service.undoLast() }
        await eventually { let now = await service.generations[key]; return now != nil && now != before }
        let snap = Task { await move(fixture, 0, 1500) }
        await eventually { await service.inFlight[key] != nil }
        gate.release()
        return (await undo.value, await snap.value)
    }

    @MainActor private static func undoThatNeverWroteKeepsItsStep(_ checks: CheckList) async {
        let fixture = Fixture(ClosePriorityFixture([("fixture.a", Fixture.rect(0, 800))], frontToBack: [0])), gate = Gate()
        defer { fixture.watchers.stop() }
        _ = await move(fixture, 0, 500)
        await busy(fixture, 0, gate)
        let (undo, snap) = await overtakeUndo(fixture, gate)
        var overtaken = false
        if case .overtaken = undo { overtaken = true }
        checks.expect(overtaken && snap.landed?.minX == 1500, "A snap takes a window over from an Undo that hasn't written yet")
        _ = await fixture.undo()
        checks.expect(fixture.frame(0).minX == 500, "Undoing that snap goes back to where the window really was")
        let second = await fixture.undo()
        checks.expect(second && fixture.frame(0).minX == 0, "The step the interrupted Undo never took back is still there")
        checks.expect(await !fixture.undo(), "Nothing is left to undo after that")
    }

    @MainActor private static func undoneTileKeepsTheWindowItMissed(_ checks: CheckList) async {
        let fixture = Fixture(ClosePriorityFixture([
            ("fixture.a", Fixture.rect(0, 800)), ("fixture.b", Fixture.rect(2000, 800)),
        ], frontToBack: [0, 1])), gate = Gate()
        defer { fixture.watchers.stop() }
        let batch = await fixture.service.newBatch()
        _ = await move(fixture, 0, 500, batch: batch)
        _ = await move(fixture, 1, 3000, batch: batch)
        await fixture.service.mergeMoves(batch)
        await busy(fixture, 0, gate)
        let (undo, _) = await overtakeUndo(fixture, gate)
        checks.expect(undo.restored && fixture.frame(1).minX == 2000 && fixture.frame(0).minX == 1500,
                      "Undoing a Tile puts back the windows no newer snap has taken")
        _ = await fixture.undo()
        let first = fixture.frame(0).minX
        _ = await fixture.undo()
        checks.expect(first == 500 && fixture.frame(0).minX == 0 && fixture.frame(1).minX == 2000,
                      "The window that Undo missed still goes back, one step at a time")
    }

    @MainActor private static func interruptedUndoKeepsWhatElseTheTileDid(_ checks: CheckList) async {
        // Tile Evenly moves only the first window, so the Undo it interrupts takes back nothing at all.
        let fixture = Fixture(ClosePriorityFixture([
            ("fixture.a", Fixture.rect(100, 1000)), ("fixture.b", Fixture.rect(1920, 1920)),
        ], frontToBack: [0, 1])), gate = Gate()
        defer { fixture.watchers.stop() }
        let tiled = (try? await fixture.executor.tile(.index(1), evenly: true, source: .automation))?.ok == true
        await busy(fixture, 0, gate)
        _ = await overtakeUndo(fixture, gate)
        _ = await fixture.undo()
        let stillEven = !fixture.watchers.noLearn.isEmpty && fixture.frame(0) == Fixture.rect(0, 1920)
        _ = await fixture.undo()
        checks.expect(tiled && stillEven && fixture.watchers.noLearn.isEmpty && fixture.frame(0) == Fixture.rect(100, 1000),
                      "What a Tile changed besides frames waits for the Undo that really takes it back")
    }

    /// The frame a glide was passing through is not a place the window was put.
    @MainActor private static func stoppedGlideGoesBackToItsStart(_ checks: CheckList) async {
        let fixture = Fixture(ClosePriorityFixture([("fixture.a", Fixture.rect(0, 800))], frontToBack: [0])), gate = Gate()
        defer { fixture.watchers.stop() }
        let glide = Task { await move(fixture, 0, 3000, duration: 30) }
        await eventually { fixture.frame(0).minX > 0 }
        await busy(fixture, 0, gate)
        _ = await overtakeUndo(fixture, gate)
        _ = await glide.value
        _ = await fixture.undo()
        let nothingLeft = await !fixture.undo()
        checks.expect(fixture.frame(0).minX == 0 && nothingLeft, "A snap over a stopped glide undoes to where the glide began, once")
    }

    // MARK: - Tickets

    /// The app shows the last position late, and the Space changes during the wait for it.
    @MainActor private static func spaceChangeDuringTheLastWait(_ checks: CheckList) async {
        let windows = ClosePriorityFixture([("fixture.a", Fixture.rect(0, 1000))], frontToBack: [0])
        let state = OSAllocatedUnfairLock(initialState: (space: UInt64(1), writes: 0, late: CGRect?.none, shown: false))
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: [
                .init(number: 1, key: "left", bounds: CGRect(x: 0, y: 0, width: 1920, height: 1000)),
                .init(number: 2, key: "right", bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1000)),
            ])
        }, workspaces: { state.withLock { ["left": 1, "right": $0.space] } }, fallbackInterval: .zero)
        let service = WindowService(readFrame: { window in
            let frame = windows.read(window)
            let late = state.withLock { state in
                // The look after the last wait: by now the Space has changed.
                if state.shown { state.space = 2 }
                state.shown = state.shown || state.late != nil
                defer { state.late = nil }
                return state.late
            }
            if let late { _ = windows.write(late, window, true) }
            return frame
        }, writeFrame: { frame, window, crossing in
            _ = windows.write(CGRect(origin: windows.read(window)!.origin, size: frame.size), window, crossing)
            state.withLock { $0.writes += 1; if $0.writes == 3 { $0.late = frame } }
            return true
        }, mutationContext: context, fullscreen: { _ in false })
        let result = await service.apply(Fixture.rect(1920, 1920), to: windows.windows[0], primaryHeight: 1000, crossingDisplays: true)
        checks.expect(result == .failed(WindowService.changedMessage), "A snap whose Space changes during its last wait isn't reported as done")
        checks.expect(await service.hasUndoSteps, "What it had moved by then can still be undone")
    }

    // MARK: - What a stopped command reports

    @MainActor private static func holdingWrites(_ windows: ClosePriorityFixture, to x: CGFloat, _ gate: Gate) -> Fixture {
        let fixture = Fixture(windows, write: { frame, window, crossing in
            if frame.minX == x { gate.pass() }
            return windows.write(frame, window, crossing)
        })
        fixture.model.settings.splitRebalancesOnSnap = false
        return fixture
    }

    /// Moves window 0 to 500 through the executor, and runs `newer` while that write is stuck in the app.
    @MainActor private static func moveOvertaken(_ fixture: Fixture, _ gate: Gate, by newer: () async -> Void) async -> CommandResult? {
        let window = fixture.windows.windows[0], width = fixture.frame(0).width
        gate.arm()
        let first = Task { () -> CommandResult? in
            do throws(CommandExecutor.Failure) {
                _ = try await fixture.executor.move(window, from: fixture.frame(0), to: Fixture.rect(500, width),
                                                    destination: fixture.display, source: .automation)
                return nil
            } catch { return error.result }
        }
        await gate.waitUntilHolding()
        await newer()
        gate.release()
        return await first.value
    }

    @MainActor private static func newerMoveOfTheSameWindow(_ checks: CheckList) async {
        let windows = ClosePriorityFixture([("fixture.a", Fixture.rect(0, 1000))], frontToBack: [0]), gate = Gate()
        let fixture = holdingWrites(windows, to: 500, gate)
        defer { fixture.watchers.stop() }
        let service = fixture.service, key = WindowService.key(for: windows.windows[0])
        var second: Task<ApplyResult, Never>?
        let result = await moveOvertaken(fixture, gate) {
            let held = await service.generations[key]
            // Straight to the service, so the first move loses its window rather than its display.
            second = Task {
                await service.apply(Fixture.rect(2000, 1000), to: windows.windows[0], primaryHeight: 1000, crossingDisplays: false)
            }
            await eventually { await service.generations[key] != held }
        }
        _ = await second?.value
        checks.expect(result?.ok == false && result?.superseded == true && fixture.frame(0).minX == 2000,
                      "A move a newer one took over is reported as superseded, not done")
    }

    @MainActor private static func newerMoveOnTheSameDisplay(_ checks: CheckList) async {
        for settings in [false, true] {
            let windows = ClosePriorityFixture([
                ("fixture.a", Fixture.rect(0, 400)), ("fixture.b", Fixture.rect(2000, 400)),
            ], frontToBack: [0, 1]), gate = Gate()
            let fixture = holdingWrites(windows, to: 500, gate)
            defer { fixture.watchers.stop() }
            let result = await moveOvertaken(fixture, gate) {
                if settings { fixture.service.mutationContext.invalidateLayouts(on: [fixture.key]) }
                else { _ = await fixture.snap(1, to: Fixture.rect(3000, 400)) }
            }
            if settings {
                checks.expect(result?.superseded == nil && result?.message == WindowService.changedMessage,
                              "A move stopped by anything else doesn't claim a newer command")
            } else {
                checks.expect(result?.superseded == true, "A move stopped by a newer one on its display is reported as superseded")
            }
        }
    }

    /// Runs `newer` while a Tile is still reading windows, and returns what the Tile then reports.
    @MainActor private static func tileOvertaken(by newer: (Fixture) async -> Void) async -> CommandResult {
        let gate = Gate()
        let windows = ClosePriorityFixture([("fixture.a", Fixture.rect(0, 1000)), ("fixture.b", Fixture.rect(2000, 900))],
                                           frontToBack: [0, 1])
        let fixture = Fixture(windows, visible: { _, _, _, retaining in
            gate.pass()
            return windows.visible(retaining: retaining)
        })
        fixture.model.settings.splitRebalancesOnSnap = false
        defer { fixture.watchers.stop() }
        gate.arm()
        let tile = Task { await fixture.executor.execute(.tileWindows(display: .index(1)), source: .automation) }
        await gate.waitUntilHolding()
        await newer(fixture)
        gate.release()
        return await tile.value
    }

    @MainActor private static func calledOffTileWithAStaleScan(_ checks: CheckList) async {
        let result = await tileOvertaken { fixture in
            _ = await fixture.undo()
            fixture.service.mutationContext.invalidateLayouts(on: [fixture.key])
        }
        checks.expect(!result.ok && result.superseded == true && result.message == "Tile undone",
                      "A Tile called off by Undo says so even when its scan has gone stale")
    }

    @MainActor private static func tileOvertakenWhileScanning(_ checks: CheckList) async {
        let result = await tileOvertaken { _ = await $0.snap(1, to: Fixture.rect(2500, 900)) }
        checks.expect(!result.ok && result.superseded == true, "A Tile stopped by a snap during its scan is reported as superseded")
        let changed = await tileOvertaken { $0.service.mutationContext.invalidateLayouts(on: [$0.key]) }
        checks.expect(!changed.ok && changed.superseded == nil && changed.message == WindowService.changedMessage,
                      "A Tile stopped by a display or Space change keeps its own message")
    }

    /// Undo arrives once every window has landed, before the Tile has reported.
    @MainActor private static func undoneBeforeTheTileReports(_ checks: CheckList) async {
        for evenly in [true, false] {
            let fixture = Fixture(ClosePriorityFixture([
                ("fixture.a", Fixture.rect(0, 1000)), ("fixture.b", Fixture.rect(2000, 900)),
            ], frontToBack: [0, 1]))
            defer { fixture.watchers.stop() }
            if !evenly {
                fixture.model.settings.learnedSplits = [
                    VerifyClosePriority.split(["fixture.a", "fixture.b"], widths: [1000, 2840], updated: 1, display: fixture.key),
                ]
            }
            let tile = Task { () -> CommandResult in
                do throws(CommandExecutor.Failure) {
                    return try await fixture.executor.tile(.index(1), evenly: evenly, source: .automation)
                } catch { return error.result }
            }
            let took = await fixture.service.undoOnceLanded(on: fixture.key)
            let result = await tile.value
            checks.expect(took && !result.ok && result.superseded == true
                              && CommandExecutor.sameFrame(fixture.frame(0), Fixture.rect(0, 1000))
                              && CommandExecutor.sameFrame(fixture.frame(1), Fixture.rect(2000, 900)),
                          "\(evenly ? "Tile Evenly" : "Tile") undone before it reports is superseded, not done")
        }
    }
}

private extension WindowService {
    /// What Undo does to a Tile, in the first turn after its step is recorded and before the Tile can add to it.
    func undoOnceLanded(on display: String) async -> Bool {
        let clock = ContinuousClock(), deadline = clock.now + .seconds(15)
        while undo.lastOrder < 0 || !batchOrders.isEmpty, clock.now < deadline { await Task.yield() }
        mutationContext.supersedeLayouts(on: [display])
        return await undoLast().restored
    }
}
