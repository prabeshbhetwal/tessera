import AppKit
import os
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
        await verifyPauseAfterLookBegan(checks)
        await verifyResume(checks)
        await verifyResumeAfterHandResize(checks)
        await verifyPersonStillMoves(checks)
        await verifyExactUndo(checks)
        await verifyReceipt(checks)
        try checks.finish()
    }

    private static func makePair(_ fixture: ClosePriorityFixture, onLook: @escaping @Sendable () -> Void = {}) -> (SplitWatchers, SettingsModel, DisplayContext) {
        let old = fixture.windows[0], new = fixture.windows[1]
        let probe = SplitWatchers.ProcessProbe(
            onScreenWindows: { [old.pid: [old.windowID!], new.pid: [new.windowID!]] }, hiddenPIDs: { [] },
            appInfo: { ($0 == new.pid ? new.bundleID : old.bundleID, false, $0 == new.pid) })
        let made = VerifySplitReopen.makeWatchers(fixture: fixture, usable: usable, probe: probe, unread: { onLook(); return [] })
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

    /// The person pauses once the look that is about to tile has read the windows. Left alone, that is the last look.
    private static func verifyPauseAfterLookBegan(_ checks: CheckList) async {
        /// Returns how many looks there were, whether one was under way at the pause, and whether nothing moved.
        func open(pausingInLook look: Int?) async -> (looks: Int, paused: Bool, untouched: Bool) {
            let fixture = pair(front: [1, 0])
            let looks = OSAllocatedUnfairLock(initialState: 0)
            let pause = OSAllocatedUnfairLock<(@MainActor @Sendable () -> Void)?>(initialState: nil)
            let (watchers, model, _) = makePair(fixture, onLook: {
                let now = looks.withLock { $0 += 1; return $0 }
                guard now == look, let pause = pause.withLock({ $0 }) else { return }
                DispatchQueue.main.sync { MainActor.assumeIsolated(pause) }
            })
            defer { watchers.stop() }
            pause.withLock { $0 = { if !watchers.pendingJoins.isEmpty { watchers.setPaused(true) } } }
            watchers.joinSoon(pid: fixture.windows[1].pid, launched: true)
            await eventually { watchers.pendingJoins.isEmpty }
            return (looks.withLock { $0 }, model.isTilingPaused, untouched(fixture))
        }
        let left = await open(pausingInLook: nil)
        checks.expect(left.looks > 0 && !left.untouched, "Left alone, that look tiles the window")
        let stopped = await open(pausingInLook: left.looks)
        checks.expect(stopped.paused && stopped.untouched, "Pausing stops a tile whose look had begun but not its move")
    }

    /// Resume pressed while a divider the person just dragged still waits to be followed and learned.
    private static func verifyResumeAfterHandResize(_ checks: CheckList) async {
        let fixture = ClosePriorityFixture([(Saved.chat, Saved.rect(0, 1200)), (Saved.editor, Saved.rect(1200, 2640))],
                                           frontToBack: [0, 1], usable: usable)
        let (watchers, model, display) = makePair(fixture)
        defer { watchers.stop() }
        watchers.setPaused(true)
        watchers.watch(fixture.visible(), display: display)
        let hand = fixture.windows[0], watcher = watchers.watchers[display.id.storageKey]
        await eventually { watcher?.isBusy == false }
        fixture.state.withLock { $0.frames[hand.windowID!]?.size.width = 1000 }
        watcher?.handle(kAXResizedNotification, element: hand.element)
        // As it is when a drag's first change arrives with the button still down.
        watcher?.handWindow = hand
        watchers.setPaused(false)
        checks.expect(model.isTilingPaused, "Resuming waits for a hand resize still being handled")
        await eventually { !model.isTilingPaused }
        let split = SplitMemory.lookup(SplitKey(display: display.id.storageKey, bundleIDs: [Saved.chat, Saved.editor]), in: model.settings.learnedSplits)
        let width = split?.slots.first { $0.bundleID == Saved.chat }?.rect.width
        checks.expect(!model.isTilingPaused && Saved.matches(fixture, [Saved.rect(0, 1000), Saved.rect(1000, 2840)]),
                      "Its neighbour still follows, then tiling resumes")
        checks.expect(width.map { abs($0 * usable.width - 1000) < 2 } == true, "The split still learns it")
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
        var seen: [(HelpEvent, MoveReceipt)] = []
        fixture.executor.onSnap = { _, event, receipt, _ in seen.append((event, receipt)) }
        func move(_ index: Int, to goal: CGRect) async {
            _ = try? await fixture.executor.move(fixture.windows.windows[index], from: fixture.frame(index), to: goal,
                                                 destination: fixture.display, source: .menu)
        }
        let start = fixture.frame(0), right = ExecutorFixture.rect(1920, 1920)
        await move(0, to: right)
        checks.expect(seen.count == 1 && seen.last?.1.moved == true && seen.last?.1.undoMarker != nil, "A snap that landed is reported with the marker of its own move")
        checks.expect(seen.last.map { SnapPosition.phrase(for: $0.0.frames[0], in: $0.0.usable) } == "is on the right",
                      "The report names where the window landed")
        await move(0, to: right)
        checks.expect(seen.count == 2 && seen.last?.1 == MoveReceipt(), "Snapping a window to where it already is counts as no move, with nothing to undo")
        await move(0, to: ExecutorFixture.rect(0, 1920))
        let marker = seen.last?.1.undoMarker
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
        let last = seen.last?.1.undoMarker
        _ = try? await fixture.executor.undoLast(expectedMarker: last ?? -1)
        checks.expect(last != nil && WindowService.matches(fixture.frame(0), ExecutorFixture.rect(0, 1920)), "Undo it puts back exactly that move")
        let count = seen.count
        await fixture.executor.reportSnap(fixture.windows.windows[0], .failed("refused"), goal: right, began: Date(), source: .ring)
        checks.expect(seen.count == count, "A snap that failed is never reported as a success")
    }

    /// Undo it belongs to the snap that offered it, even when the same window moves again before that snap is reported.
    private static func verifyReceipt(_ checks: CheckList) async {
        for balanced in [false, true] {
            let how = balanced ? "balanced" : "single"
            let fixture = ExecutorFixture(ClosePriorityFixture([(Saved.chat, ExecutorFixture.rect(0, 1200)), (Saved.editor, ExecutorFixture.rect(1200, 2640))],
                                                               frontToBack: [0, 1]))
            defer { fixture.watchers.stop() }
            fixture.model.settings.splitRebalancesOnSnap = balanced
            var receipt: MoveReceipt?
            fixture.executor.onSnap = { _, _, made, _ in receipt = made }
            let window = fixture.windows.windows[0], goal = ExecutorFixture.rect(0, 1920), later = ExecutorFixture.rect(960, 1920)
            let landed = await fixture.snap(0, to: goal)
            let own = await fixture.service.latestUndoMarker
            _ = await fixture.service.apply(later, to: window, primaryHeight: fixture.windows.usable.height, crossingDisplays: false)
            await fixture.executor.reportSnap(window, landed, goal: goal, began: .distantPast, source: .ring)
            let newest = await fixture.service.latestUndoMarker
            checks.expect(receipt?.moved == true && own != nil && receipt?.undoMarker == own && own != newest,
                          "A \(how) snap reports its own marker, not that of a later move of the same window")
            _ = try? await fixture.executor.undoLast(expectedMarker: receipt?.undoMarker ?? -1)
            checks.expect(WindowService.matches(fixture.frame(0), later), "Its Undo leaves the later move alone (\(how))")
        }
    }
}
