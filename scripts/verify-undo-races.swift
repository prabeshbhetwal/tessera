import AppKit
import os
import TesseraCore

/// Undo and snaps meeting a slow app, a newer command or a late window (review of PRO-175).
enum VerifyUndoRaces {
    private typealias Fixture = ExecutorFixture

    @MainActor static func run() async throws {
        let checks = CheckList()
        await queuedUndoLeavesANewerSnap(checks)
        await queuedUndoSplitsATile(checks)
        await snapDuringUndoLeavesTheActorFree(checks)
        await lateDestinationStillCounts(checks)
        await overtakenSkipStillExcludes(checks)
        try checks.finish()
    }

    /// Three windows, each its own app; writes to the last wait at `gate` once it is armed.
    @MainActor private static func slowThird(_ gate: Gate) -> Fixture {
        let windows = ClosePriorityFixture([
            ("fixture.a", Fixture.rect(0, 800)), ("fixture.b", Fixture.rect(1000, 800)), ("fixture.slow", Fixture.rect(3000, 800)),
        ], frontToBack: [0, 1, 2])
        let slow = windows.windows[2]
        return Fixture(windows, write: { frame, window, crossing in
            if window == slow { gate.pass() }
            return windows.write(frame, window, crossing)
        })
    }

    @MainActor private static func move(_ fixture: Fixture, _ index: Int, _ x: CGFloat, batch: Int? = nil) async -> ApplyResult {
        await fixture.service.apply(Fixture.rect(x, 800), to: fixture.windows.windows[index], primaryHeight: 1000,
                                    crossingDisplays: false, batch: batch)
    }

    /// Undoes the slow window's move, queues a second Undo behind it, runs `newer`, then lets both finish.
    @MainActor private static func undoTwice(_ fixture: Fixture, _ gate: Gate, newer: () async -> Void) async
        -> (first: Bool, second: Result<String?, CommandExecutor.Failure>) {
        gate.arm()
        let first = Task { await fixture.undo() }
        await gate.waitUntilHolding()
        let second = Task { () -> Result<String?, CommandExecutor.Failure> in
            do throws(CommandExecutor.Failure) { return .success(try await fixture.executor.undoLast()) } catch { return .failure(error) }
        }
        await eventually { !fixture.executor.undoWaiters.isEmpty }
        await newer()
        gate.release()
        return (await first.value, await second.value)
    }

    @MainActor private static func queuedUndoLeavesANewerSnap(_ checks: CheckList) async {
        let gate = Gate(), fixture = slowThird(gate)
        defer { fixture.watchers.stop() }
        _ = await move(fixture, 0, 500)
        _ = await move(fixture, 2, 2800)
        let (first, second) = await undoTwice(fixture, gate) { _ = await move(fixture, 0, 1500) }
        var overtaken = false
        if case let .failure(failure) = second { overtaken = failure.superseded }
        checks.expect(first && overtaken && fixture.frame(0).minX == 1500 && fixture.frame(2).minX == 3000,
                      "A queued Undo leaves a newer snap of its window alone and says it was overtaken")
        _ = await fixture.undo()
        let back = fixture.frame(0).minX
        _ = await fixture.undo()
        checks.expect(back == 500 && fixture.frame(0).minX == 0, "The step that Undo left behind is still there for later")
    }

    @MainActor private static func queuedUndoSplitsATile(_ checks: CheckList) async {
        let gate = Gate(), fixture = slowThird(gate)
        defer { fixture.watchers.stop() }
        let batch = await fixture.service.newBatch()
        _ = await move(fixture, 0, 500, batch: batch)
        _ = await move(fixture, 1, 2000, batch: batch)
        await fixture.service.mergeMoves(batch)
        _ = await move(fixture, 2, 2800)
        let (_, second) = await undoTwice(fixture, gate) { _ = await move(fixture, 0, 1500) }
        let note = try? second.get()
        checks.expect(fixture.frame(0).minX == 1500 && fixture.frame(1).minX == 1000 && note != nil,
                      "Undoing a group names the window a newer snap has taken and puts back the rest")
    }

    /// A glide is under way when Undo's write gets stuck in the app, and the same window is then snapped again.
    @MainActor private static func snapDuringUndoLeavesTheActorFree(_ checks: CheckList) async {
        let windows = ClosePriorityFixture([("fixture.a", Fixture.rect(0, 800))], frontToBack: [0]), gate = Gate()
        let enhanced = OSAllocatedUnfairLock(initialState: (on: true, writtenWhileOn: false))
        let fixture = Fixture(windows, write: { frame, window, crossing in
            if frame.minX == 0 { gate.pass() }
            enhanced.withLock { if $0.on { $0.writtenWhileOn = true } }
            return windows.write(frame, window, crossing)
        }, enhancedUI: EnhancedUI(isOn: { _ in enhanced.withLock { $0.on } }, set: { _, on in enhanced.withLock { $0.on = on } }))
        defer { fixture.watchers.stop() }
        let service = fixture.service, window = windows.windows[0]
        let glide = Task {
            await service.apply(Fixture.rect(2000, 800), to: window, primaryHeight: 1000, crossingDisplays: false, duration: 10)
        }
        await eventually { fixture.frame(0).minX >= 100 }
        gate.arm()
        let undo = Task { await service.undoLast() }
        await gate.waitUntilHolding()
        // The interrupted glide is over once it has handed Enhanced UI back.
        _ = await glide.value
        let afterGlide = gate.holding
        let snap = Task { await move(fixture, 0, 1500) }
        await eventually { await !service.inFlight.isEmpty }
        _ = await service.hasUndoSteps
        let afterSnap = gate.holding
        gate.release()
        let undone = await undo.value, landed = await snap.value.landed
        checks.expect(afterGlide, "A glide Undo interrupts hands Enhanced UI back without blocking the window service")
        checks.expect(afterSnap, "Snapping a window Undo is still restoring doesn't block the window service")
        if case .overtaken = undone {} else { checks.expect(false, "An Undo overtaken midway says so") }
        // The lane still has the last hand-back queued.
        await FrameWriteLane.run(for: window.pid) {}
        checks.expect(landed?.minX == 1500 && fixture.frame(0).minX == 1500 && enhanced.withLock { $0.on && !$0.writtenWhileOn },
                      "The newer snap lands, and Enhanced UI is off for every write and on afterwards")
        _ = await service.undoLast()
        checks.expect(fixture.frame(0).minX == 0, "Undoing that snap goes back to where Undo was putting the window")
    }

    @MainActor private static func lateDestinationStillCounts(_ checks: CheckList) async {
        for arrives in [true, false] {
            let windows = ClosePriorityFixture([("fixture.a", Fixture.rect(0, 1000))], frontToBack: [0])
            let context = WindowMutationContext(topology: {
                WindowTopology(primary: 1, displays: [
                    .init(number: 1, key: "left", bounds: CGRect(x: 0, y: 0, width: 1920, height: 1000)),
                    .init(number: 2, key: "right", bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1000)),
                ])
            }, workspaces: { ["left": 1, "right": 1] }, fallbackInterval: .zero)
            let app = OSAllocatedUnfairLock(initialState: (writes: 0, late: CGRect?.none))
            // The app takes each size at once. The position of the last write shows only from the second look (or never).
            let service = WindowService(readFrame: { window in
                let frame = windows.read(window)
                let late = app.withLock { let late = $0.late; $0.late = nil; return late }
                if let late { _ = windows.write(late, window, true) }
                return frame
            }, writeFrame: { frame, window, crossing in
                _ = windows.write(CGRect(origin: windows.read(window)!.origin, size: frame.size), window, crossing)
                app.withLock { $0.writes += 1; if arrives, $0.writes == 3 { $0.late = frame } }
                return true
            }, mutationContext: context, fullscreen: { _ in false })
            let goal = Fixture.rect(1920, 1920)
            let result = await service.apply(goal, to: windows.windows[0], primaryHeight: 1000, crossingDisplays: true)
            if arrives { checks.expect(result == .applied(goal), "A snap to another display waits for a late position") }
            else { checks.expect(result.failed, "A window that never reaches the other display is still reported") }
        }
    }

    /// Undo and Don't Auto-Tile, when the window is snapped again before it is back.
    @MainActor private static func overtakenSkipStillExcludes(_ checks: CheckList) async {
        let gate = Gate(), fixture = slowThird(gate)
        defer { fixture.watchers.stop() }
        _ = await move(fixture, 2, 2800)
        let marker = await fixture.service.latestUndoMarker
        gate.arm()
        let skip = Task {
            try? await fixture.executor.undoAndSkipAutoTile(bundleID: "fixture.slow", appName: "Slow", expectedMarker: marker)
        }
        await gate.waitUntilHolding()
        let snap = Task { await move(fixture, 2, 1500) }
        await eventually { await !fixture.service.inFlight.isEmpty }
        gate.release()
        let result = await skip.value
        _ = await snap.value
        checks.expect(result?.ok == true && result?.message == "Slow won’t be auto-tiled"
                          && fixture.model.settings.autoTileExcludedBundleIDs.contains("fixture.slow"),
                      "Undo and Don't Auto-Tile keeps the choice when a newer snap has the window, without claiming it was undone")
    }
}
