import AppKit
import os
import TesseraCore

/// What Just Happened? after a command stopped early (PRO-178), through the real `CommandExecutor` and journal. A `Gate`
/// holds the older command, so the order never depends on timing.
enum VerifyHelpOutcomes {
    typealias Fixture = ExecutorFixture
    typealias Kind = HelpEventKind

    /// Fixture windows whose writes can be held, dropped or refused, and the journal of what the executor reports.
    @MainActor final class Scene {
        struct Writes { var heldX: CGFloat?, droppingHeld = false, ignored: Set<CGWindowID> = [] }
        let writes = OSAllocatedUnfairLock(initialState: Writes())
        let write = Gate(), scan = Gate()
        let windows: ClosePriorityFixture
        let fixture: Fixture
        var journal = HelpJournal()
        var kinds: [Kind] { journal.events.map(\.kind) }

        init(_ slots: [CGRect], secondDisplay: Bool = false) {
            let windows = ClosePriorityFixture(slots.enumerated().map { ("fixture.\($0)", $1) }, frontToBack: Array(slots.indices))
            let (writes, write, scan) = (writes, write, scan)
            self.windows = windows
            fixture = Fixture(windows, secondDisplay: secondDisplay, write: { frame, window, crossing in
                let now = writes.withLock { $0 }
                if frame.minX == now.heldX {
                    write.pass()
                    if now.droppingHeld { return true }
                }
                return now.ignored.contains(window.windowID!) || windows.write(frame, window, crossing)
            }, visible: { display, _, _, retaining in
                scan.pass()
                return windows.visible(on: display, retaining: retaining)
            })
            fixture.model.settings.splitRebalancesOnSnap = false
            fixture.executor.onEvent = { [weak self] in self?.journal.record($0) }
        }

        func hold(writesAt x: CGFloat, dropping: Bool = false) {
            writes.withLock { $0.heldX = x; $0.droppingHeld = dropping }
            write.arm()
        }
        func ignore(_ indices: [Int]) { writes.withLock { $0.ignored = Set(indices.map { windows.windows[$0].windowID! }) } }

        func tile(evenly: Bool = true, display: Int = 1) -> Task<CommandResult, Never> {
            Task {
                await fixture.executor.execute(evenly ? .tileEvenly(display: .index(display)) : .tileWindows(display: .index(display)),
                                               source: .automation)
            }
        }

        /// What a shortcut, cycle or menu item does once it knows its window.
        func snap(_ index: Int, to x: CGFloat, on display: DisplayContext? = nil,
                  cycle: HelpEvent.CycleStep? = nil) -> Task<CommandResult, Never> {
            Task {
                do throws(CommandExecutor.Failure) {
                    let goal = Fixture.rect(x, fixture.frame(index).width)
                    _ = try await fixture.executor.move(windows.windows[index], from: fixture.frame(index), to: goal,
                                                        destination: display ?? fixture.display, source: .automation,
                                                        cycle: cycle)
                    return .success
                } catch { return error.result }
            }
        }

        /// Starts `newer` and waits until it has taken window `index` over.
        func takeOver<T>(_ index: Int, with newer: () -> Task<T, Never>) async -> Task<T, Never> {
            let key = WindowService.key(for: windows.windows[index]), held = await fixture.service.generations[key]
            let task = newer()
            await eventually { await fixture.service.generations[key] != held }
            return task
        }

        func changeSpace() { fixture.service.mutationContext.invalidateLayouts(on: [fixture.key]) }
        /// Whether any entry has an Undo button.
        var offersUndo: Bool { journal.events.contains { CoachScript.steps(for: $0).contains { $0.actions.contains(.undoMove) } } }
    }

    @MainActor static func run() async throws {
        let checks = CheckList()
        await tileCalledOffWhileScanning(checks)
        await tileStoppedPartway(checks)
        await tileStoppedBeforeAnythingMoved(checks)
        await tileTakenOver(checks)
        await tileRefusedOrChanged(checks)
        await snapTakenOver(checks)
        await snapStoppedByUndo(checks)
        await snapRefusedOrChanged(checks)
        await undoThatPutNothingBack(checks)
        await partialTileOffersUndoOnlyForMoves(checks)
        try checks.finish()
    }

    @MainActor static let slots = [ExecutorFixture.rect(0, 1000), ExecutorFixture.rect(2000, 900)]
    static func isSnap(_ kind: Kind?) -> Bool { if case .snapped = kind { true } else { false } }
    static func isSnapStopped(_ kind: Kind?, _ reason: HelpEvent.StopReason) -> Bool {
        if case .stopped(.snap, reason) = kind { true } else { false }
    }

    // MARK: - Tile

    @MainActor private static func tileCalledOffWhileScanning(_ checks: CheckList) async {
        let scene = Scene(slots)
        defer { scene.fixture.watchers.stop() }
        scene.scan.arm()
        let tile = scene.tile()
        await scene.scan.waitUntilHolding()
        let undone = await scene.fixture.undo()
        checks.expect(undone && scene.kinds == [.stopped(.tile, .undone)] && !scene.offersUndo,
                      "A Tile that Undo called off: Undo stopped it and no windows moved")
        _ = await scene.snap(1, to: 2500).value
        let stillScanning = scene.scan.holding
        scene.scan.release()
        let result = await tile.value
        checks.expect(stillScanning && result.superseded == true && scene.kinds.count == 2 && isSnap(scene.kinds.last) && scene.fixture.frame(0) == slots[0],
                      "A snap made before the called-off Tile returns stays the latest entry")
    }

    @MainActor private static func tileStoppedPartway(_ checks: CheckList) async {
        let scene = Scene(slots)
        defer { scene.fixture.watchers.stop() }
        scene.hold(writesAt: 1920)
        let tile = scene.tile()
        await scene.write.waitUntilHolding()
        await eventually { scene.fixture.frame(0).width == 1920 }
        let undo = await scene.takeOver(1) { Task { await scene.fixture.undo() } }
        scene.write.release()
        let (undone, result) = (await undo.value, await tile.value)
        checks.expect(undone && result.superseded == true && scene.fixture.frame(0) == slots[0] && scene.fixture.frame(1) == slots[1]
                          && scene.kinds == [.undone(windows: 2, stoppedTile: true)] && !scene.offersUndo,
                      "A Tile that Undo stopped partway: Undo put the windows back, in one entry")
    }

    @MainActor private static func tileStoppedBeforeAnythingMoved(_ checks: CheckList) async {
        let scene = Scene([Fixture.rect(0, 1920), slots[1]])
        defer { scene.fixture.watchers.stop() }
        scene.hold(writesAt: 1920, dropping: true)
        let tile = scene.tile()
        await scene.write.waitUntilHolding()
        let undo = await scene.takeOver(1) { Task { await scene.fixture.undo() } }
        scene.write.release()
        _ = (await undo.value, await tile.value)
        checks.expect(scene.kinds == [.stopped(.tile, .undone)] && scene.fixture.frame(1) == slots[1],
                      "A Tile stopped after its scan, with no window moved yet, doesn't claim that any went back")
    }

    @MainActor private static func tileTakenOver(_ checks: CheckList) async {
        for scanning in [true, false] {
            let scene = Scene(slots), gate = scanning ? scene.scan : scene.write
            defer { scene.fixture.watchers.stop() }
            if scanning { gate.arm() } else { scene.hold(writesAt: 1920) }
            let tile = scene.tile()
            await gate.waitUntilHolding()
            _ = await scene.snap(0, to: 500).value
            let stillRunning = gate.holding
            gate.release()
            let result = await tile.value
            checks.expect(stillRunning && result.superseded == true && scene.kinds.count == 2 && scene.kinds.first == .stopped(.tile, .overtaken)
                              && isSnap(scene.kinds.last) && !scene.offersUndo,
                          "A Tile taken over while \(scanning ? "reading" : "moving") windows: a newer command took over, behind that command")
        }
    }

    @MainActor private static func tileRefusedOrChanged(_ checks: CheckList) async {
        let scene = Scene(slots)
        defer { scene.fixture.watchers.stop() }
        scene.ignore([0, 1])
        let refused = await scene.tile().value
        checks.expect(refused.superseded == nil && refused.message?.hasPrefix("Couldn’t fit all") == true
                          && scene.kinds == [.stopped(.tile, .failed(refused.message ?? ""))] && !scene.offersUndo,
                      "A Tile that the apps refused keeps its own message")
        scene.ignore([])
        scene.scan.arm()
        let tile = scene.tile()
        await scene.scan.waitUntilHolding()
        scene.changeSpace()
        scene.scan.release()
        let changed = await tile.value
        checks.expect(changed.message == WindowService.changedMessage
                          && scene.kinds.last == .stopped(.tile, .failed(WindowService.changedMessage)),
                      "A Tile stopped by a display or Space change keeps its own message")
    }

    // MARK: - One window

    @MainActor private static func snapTakenOver(_ checks: CheckList) async {
        for sameWindow in [true, false] {
            let scene = Scene(slots)
            defer { scene.fixture.watchers.stop() }
            scene.hold(writesAt: 500)
            let first = scene.snap(0, to: 500)
            await scene.write.waitUntilHolding()
            let newer: Task<CommandResult, Never>
            if sameWindow { newer = await scene.takeOver(0) { scene.snap(0, to: 1500) } } else {
                newer = scene.snap(1, to: 2500)
                _ = await newer.value
            }
            scene.write.release()
            let result = await first.value
            _ = await newer.value
            checks.expect(result.superseded == true && scene.kinds.count == 2 && isSnapStopped(scene.kinds.first, .overtaken)
                              && isSnap(scene.kinds.last),
                          "A snap taken over by one of \(sameWindow ? "the same window" : "another window") says so, behind the newer snap")
        }
    }

    @MainActor private static func snapStoppedByUndo(_ checks: CheckList) async {
        let scene = Scene(slots)
        defer { scene.fixture.watchers.stop() }
        scene.hold(writesAt: 500)
        let first = scene.snap(0, to: 500)
        await scene.write.waitUntilHolding()
        let undo = await scene.takeOver(0) { Task { await scene.fixture.undo() } }
        scene.write.release()
        _ = (await undo.value, await first.value)
        checks.expect(scene.kinds == [.undone(windows: 1)] && scene.fixture.frame(0) == slots[0],
                      "A snap that Undo stopped leaves only Undo's entry, not a newer command's")
    }

    @MainActor private static func snapRefusedOrChanged(_ checks: CheckList) async {
        let scene = Scene(slots)
        defer { scene.fixture.watchers.stop() }
        scene.ignore([0])
        let refused = await scene.snap(0, to: 500).value
        checks.expect(refused.message == WindowService.refusedMessage && isSnapStopped(scene.kinds.last, .failed(WindowService.refusedMessage)),
                      "A snap that the app refused keeps its own message")
        scene.ignore([])
        scene.hold(writesAt: 500)
        let snap = scene.snap(0, to: 500)
        await scene.write.waitUntilHolding()
        scene.changeSpace()
        scene.write.release()
        let changed = await snap.value
        checks.expect(changed.superseded == nil && isSnapStopped(scene.kinds.last, .failed(WindowService.changedMessage)),
                      "A snap stopped by a display or Space change keeps its own message")
    }

    // MARK: - Undo

    @MainActor private static func undoThatPutNothingBack(_ checks: CheckList) async {
        let scene = Scene(slots)
        defer { scene.fixture.watchers.stop() }
        _ = await scene.snap(0, to: 500).value
        scene.ignore([0])
        let refused = await !scene.fixture.undo()
        var keepsMessage = false
        if case let .stopped(.undo, .failed(message)) = scene.kinds.last { keepsMessage = message.hasPrefix("Couldn’t restore") }
        checks.expect(refused && keepsMessage, "An Undo that the app refused keeps its own message")
        scene.ignore([])
        scene.hold(writesAt: 0)
        let undo = Task { await scene.fixture.undo() }
        await scene.write.waitUntilHolding()
        let newer = await scene.takeOver(0) { scene.snap(0, to: 1500) }
        scene.write.release()
        _ = (await undo.value, await newer.value)
        checks.expect(scene.kinds.dropFirst(2).first == .stopped(.undo, .overtaken) && scene.kinds.count == 4 && isSnap(scene.kinds.last),
                      "An Undo that a newer snap took over says so, behind that snap")
    }

    @MainActor private static func partialTileOffersUndoOnlyForMoves(_ checks: CheckList) async {
        for (ignored, moved) in [([0, 1], false), ([1], true)] {
            let scene = Scene([Fixture.rect(100, 700), slots[1]])
            defer { scene.fixture.watchers.stop() }
            scene.fixture.model.settings.learnedSplits = [
                VerifyClosePriority.split(["fixture.0", "fixture.1"], widths: [1000, 2840], updated: 1, display: scene.fixture.key),
            ]
            scene.ignore(ignored)
            _ = await scene.tile(evenly: false).value
            // The refused window leaves a gap, and the Tile counts neither window beside a gap as tiled.
            var partial = false
            if case .tilePartial(0, 2, _) = scene.kinds.last { partial = true }
            checks.expect(partial && scene.offersUndo == moved && (scene.fixture.frame(0).minX == 0) == moved
                              && scene.fixture.frame(1) == slots[1],
                          "A Tile that couldn't fit its windows \(moved ? "offers Undo for the one it moved" : "doesn't offer Undo when none moved")")
        }
    }
}
