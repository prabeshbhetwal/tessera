import AppKit
import TesseraCore

/// Pause Automatic Tiling stops what Tessera starts and nothing the person asks for, resuming moves nothing, and setup's
/// Undo takes back exactly the snap it saw (PRO-199).
@MainActor
enum VerifyPausedTiling {
    private typealias Saved = VerifySavedSplits
    private static let usable = VerifySavedSplits.usable

    static func run() async throws {
        let checks = CheckList()
        for paused in [false, true] {
            await verifyOpen(checks, paused: paused)
            await verifyClose(checks, paused: paused)
            await verifyRestore(checks, paused: paused)
        }
        await verifyPauseDuringLook(checks)
        await verifyResume(checks)
        await verifyPersonStillMoves(checks)
        await verifyExactUndo(checks)
        try checks.finish()
    }

    private static func makePair(_ fixture: ClosePriorityFixture) -> (SplitWatchers, SettingsModel, DisplayContext) {
        let old = fixture.windows[0], new = fixture.windows[1]
        let probe = SplitWatchers.ProcessProbe(
            onScreenWindows: { [old.pid: [old.windowID!], new.pid: [new.windowID!]] }, hiddenPIDs: { [] },
            appInfo: { ($0 == new.pid ? new.bundleID : old.bundleID, false, $0 == new.pid) })
        let made = VerifySplitReopen.makeWatchers(fixture: fixture, usable: usable, probe: probe)
        made.1.settings.learnedSplits = [Saved.narrowSplit(made.2.id.storageKey)]
        return made
    }

    private static func pair(front: [Int]) -> ClosePriorityFixture {
        ClosePriorityFixture([(Saved.editor, Saved.rect(900, 2000)), (Saved.chat, Saved.rect(0, 1200))], frontToBack: front, usable: usable)
    }

    private static func untouched(_ fixture: ClosePriorityFixture) -> Bool { fixture.state.withLock { $0.writes.isEmpty } }

    private static func verifyOpen(_ checks: CheckList, paused: Bool) async {
        let fixture = pair(front: [1, 0])
        let (watchers, _, _) = makePair(fixture)
        defer { watchers.stop() }
        watchers.setPaused(paused)
        watchers.joinSoon(pid: fixture.windows[1].pid, launched: true)
        await eventually { watchers.pendingJoins.isEmpty }
        checks.expect(untouched(fixture) == paused, paused ? "Paused: a window that opens moves nothing" : "Not paused: a window that opens is tiled")
    }

    private static func verifyClose(_ checks: CheckList, paused: Bool) async {
        let fixture = ClosePriorityFixture([(Saved.chat, Saved.rect(0, 1200)), (Saved.editor, Saved.rect(1200, 1400)),
                                            ("fixture.third", Saved.rect(2600, 1240))], frontToBack: [0, 1, 2], usable: usable)
        let (watchers, _, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: usable)
        defer { watchers.stop() }
        let key = display.id.storageKey
        watchers.setPaused(paused)
        watchers.watch(fixture.visible(), display: display)
        fixture.remove(2)
        watchers.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[2].element)
        checks.expect(watchers.pendingFills[key] != nil, "A close was noticed")
        await eventually { watchers.pendingFills[key] == nil }
        checks.expect(untouched(fixture) == paused, paused ? "Paused: a window that closes leaves its gap" : "Not paused: a closed window’s gap is filled")
    }

    private static func verifyRestore(_ checks: CheckList, paused: Bool) async {
        let fixture = pair(front: [1, 0])
        let (watchers, _, _) = makePair(fixture)
        defer { watchers.stop() }
        watchers.setPaused(paused)
        await watchers.restoreKnownGroups()
        checks.expect(untouched(fixture) == paused, paused ? "Paused: waking or reconnecting restores no group" : "Not paused: a known group is restored")
    }

    /// The look is already queued when the person pauses.
    private static func verifyPauseDuringLook(_ checks: CheckList) async {
        let fixture = pair(front: [1, 0])
        let (watchers, _, _) = makePair(fixture)
        defer { watchers.stop() }
        watchers.joinSoon(pid: fixture.windows[1].pid, launched: true)
        checks.expect(!watchers.pendingJoins.isEmpty, "A look for the new window was queued")
        watchers.setPaused(true)
        await eventually { watchers.pendingJoins.isEmpty }
        checks.expect(untouched(fixture), "Pausing stops a tile that was queued but had not begun")
    }

    private static func verifyResume(_ checks: CheckList) async {
        let fixture = pair(front: [1, 0])
        let (watchers, model, display) = makePair(fixture)
        defer { watchers.stop() }
        watchers.setPaused(true)
        watchers.joinSoon(pid: fixture.windows[1].pid, launched: true)
        watchers.beginOwnMove()
        watchers.setPaused(false)
        checks.expect(model.isTilingPaused, "Resuming waits for a move under way")
        watchers.endOwnMove()
        await eventually { !model.isTilingPaused }
        try? await Task.sleep(for: .seconds(2))
        checks.expect(!model.isTilingPaused && untouched(fixture), "Resuming moves nothing, whatever opened during the pause")
        watchers.setPaused(true)
        watchers.beginOwnMove()
        watchers.setPaused(false)
        watchers.setPaused(true)
        watchers.endOwnMove()
        try? await Task.sleep(for: .milliseconds(200))
        checks.expect(model.isTilingPaused, "Pausing again while a resume waits stays paused")
        watchers.setPaused(false)
        await watchers.restoreKnownGroups()
        checks.expect(Saved.matches(fixture, [Saved.rect(400, 3440), Saved.rect(0, 400)]) && watchers.displays.displays == [display],
                      "Automatic tiling works again after resuming")
    }

    private static func verifyPersonStillMoves(_ checks: CheckList) async {
        let fixture = ExecutorFixture(ClosePriorityFixture([(Saved.chat, ExecutorFixture.rect(0, 1200)), (Saved.editor, ExecutorFixture.rect(1200, 2640))],
                                                           frontToBack: [0, 1]))
        defer { fixture.watchers.stop() }
        fixture.watchers.setPaused(true)
        _ = await fixture.snap(0, to: ExecutorFixture.rect(0, 1920))
        checks.expect(WindowService.matches(fixture.frame(0), ExecutorFixture.rect(0, 1920)), "Paused: the person’s own snap still works")
        checks.expect(WindowService.matches(fixture.frame(1), ExecutorFixture.rect(1920, 1920)), "Paused: that snap still balances its neighbour")
        checks.expect(await fixture.undo() && WindowService.matches(fixture.frame(0), ExecutorFixture.rect(0, 1200)), "Paused: Undo still works")
    }

    private static func verifyExactUndo(_ checks: CheckList) async {
        let fixture = ExecutorFixture(ClosePriorityFixture([(Saved.chat, ExecutorFixture.rect(0, 1200)), (Saved.editor, ExecutorFixture.rect(1200, 2640))],
                                                           frontToBack: [0, 1]))
        defer { fixture.watchers.stop() }
        fixture.model.settings.splitRebalancesOnSnap = false
        var seen: [(HelpEvent, Int?)] = []
        fixture.executor.onSnap = { seen.append(($0, $1)) }
        func move(_ index: Int, to goal: CGRect) async {
            _ = try? await fixture.executor.move(fixture.windows.windows[index], from: fixture.frame(index), to: goal,
                                                 destination: fixture.display, source: .menu)
        }
        let start = fixture.frame(0), right = ExecutorFixture.rect(1920, 1920)
        await move(0, to: right)
        checks.expect(seen.count == 1 && seen.last?.1 != nil, "A snap that landed is reported with the marker of its own move")
        checks.expect(seen.last.map { SnapPosition.phrase(for: $0.0.frames[0], in: $0.0.usable) } == "is on the right",
                      "The report names where the window landed")
        await move(0, to: right)
        checks.expect(seen.count == 2 && seen.last?.1 == nil, "Snapping a window to where it already is offers no older move to undo")
        await move(0, to: ExecutorFixture.rect(0, 1920))
        let marker = seen.last?.1
        await move(1, to: right)
        let editor = fixture.frame(1)
        do {
            try await fixture.executor.undoLast(expectedMarker: marker ?? -1)
            checks.expect(false, "Undo it refuses once something newer has moved")
        } catch {
            checks.expect(marker != nil && fixture.frame(1) == editor, "Undo it refuses once something newer has moved")
        }
        checks.expect(await fixture.undo(), "The newer move undoes on its own")
        await move(0, to: start)
        let last = seen.last?.1
        _ = try? await fixture.executor.undoLast(expectedMarker: last ?? -1)
        checks.expect(last != nil && WindowService.matches(fixture.frame(0), ExecutorFixture.rect(0, 1920)), "Undo it puts back exactly that move")
        let count = seen.count
        await fixture.executor.reportSnap(fixture.windows.windows[0], .failed("refused"), goal: right, began: Date(), source: .ring)
        checks.expect(seen.count == count, "A snap that failed is never reported as a success")
    }
}
