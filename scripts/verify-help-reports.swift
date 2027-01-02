import AppKit
import TesseraCore

/// What a card says and where it opens, for commands that a display, an Undo or a newer move caught (PRO-178). Every entry
/// comes from the real `CommandExecutor`, as in `VerifyHelpOutcomes`.
enum VerifyHelpReports {
    private typealias Outcomes = VerifyHelpOutcomes
    private typealias Fixture = ExecutorFixture

    @MainActor static func run() async throws {
        let checks = CheckList()
        await snapStoppedBeforeItMoved(checks)
        await snapWhoseDisplayWent(checks)
        await tileWhoseDisplayWent(checks)
        await undoGoneFromAnOldTile(checks)
        await undoGoneWithAMinimisedWindow(checks)
        await newestRequestWins(checks)
        await snapAcrossDisplays(checks)
        try checks.finish()
    }

    @MainActor private static func snapStoppedBeforeItMoved(_ checks: CheckList) async {
        let scene = Outcomes.Scene(Outcomes.slots)
        defer { scene.fixture.watchers.stop() }
        scene.hold(writesAt: 500, dropping: true)
        let snap = scene.snap(0, to: 500)
        await scene.write.waitUntilHolding()
        let undo = await scene.takeOver(0) { Task { await scene.fixture.undo() } }
        scene.write.release()
        _ = (await undo.value, await snap.value)
        checks.expect(scene.kinds.count == 1 && Outcomes.isSnapStopped(scene.kinds.last, .undone)
                          && scene.fixture.frame(0) == Outcomes.slots[0] && !scene.offersUndo,
                      "A snap that Undo stopped before its window moved doesn't claim that it went back")
    }

    @MainActor private static func snapWhoseDisplayWent(_ checks: CheckList) async {
        let scene = Outcomes.Scene(Outcomes.slots, secondDisplay: true)
        defer { scene.fixture.watchers.stop() }
        scene.hold(writesAt: 4340)
        let snap = scene.snap(0, to: 4340, on: scene.fixture.second)
        await scene.write.waitUntilHolding()
        scene.fixture.unplugSecond()
        scene.write.release()
        let result = await snap.value
        checks.expect(result.message == WindowService.changedMessage && scene.kinds.count == 1
                          && Outcomes.isSnapStopped(scene.kinds.last, .failed(WindowService.changedMessage))
                          && scene.fixture.cardDisplay(for: scene.journal.latest) == scene.fixture.display,
                      "A snap whose display was unplugged says so, on the display that is left")
    }

    @MainActor private static func tileWhoseDisplayWent(_ checks: CheckList) async {
        for scanning in [true, false] {
            let scene = Outcomes.Scene([Fixture.rect(3840, 1000), Fixture.rect(5840, 900)], secondDisplay: true)
            let gate = scanning ? scene.scan : scene.write
            defer { scene.fixture.watchers.stop() }
            if scanning { gate.arm() } else { scene.hold(writesAt: 5760) }
            let tile = scene.tile(display: 2)
            await gate.waitUntilHolding()
            let reached = gate.holding
            scene.fixture.unplugSecond()
            gate.release()
            let result = await tile.value
            checks.expect(reached && result.message == WindowService.changedMessage
                              && scene.kinds == [.stopped(.tile, .failed(WindowService.changedMessage))]
                              && scene.fixture.cardDisplay(for: scene.journal.latest) == scene.fixture.display,
                          "A Tile whose display was unplugged while \(scanning ? "reading" : "moving") windows says so, on the display that is left")
        }
    }

    /// The app's own `HelpCenter` over a scene whose Tile moved window 0 and couldn't fit window 1.
    @MainActor private final class PartialTile {
        let scene = Outcomes.Scene([Fixture.rect(100, 700), Outcomes.slots[1]])
        let help: HelpCenter
        var offersUndo: Bool { help.tour?.steps.contains { $0.actions.contains(.undoMove) } ?? false }

        init() async {
            let fixture = scene.fixture
            help = HelpCenter(model: fixture.model, displays: fixture.displays, executor: fixture.executor,
                              presenter: WindowPresenter(), showHUD: { _ in }, isRingOpen: { false })
            fixture.model.settings.help.autoShow = false
            fixture.model.settings.splitOnMinimise = .leaveSpace
            fixture.model.settings.learnedSplits = [
                VerifyClosePriority.split(["fixture.0", "fixture.1"], widths: [1000, 2840], updated: 1, display: fixture.key),
            ]
            fixture.executor.onEvent = { [help] in help.record($0) }
            scene.ignore([1])
            _ = await scene.tile(evenly: false).value
            scene.ignore([])
        }

        /// Opens the latest entry, as ⌃⌥/ does, and waits for its card.
        func open() async {
            let shown = CoachController.presented
            help.explainLatest()
            await eventually { CoachController.presented != shown }
        }
    }

    @MainActor private static func undoGoneFromAnOldTile(_ checks: CheckList) async {
        let tile = await PartialTile()
        defer { tile.scene.fixture.watchers.stop() }
        await tile.open()
        let before = tile.offersUndo
        _ = await tile.scene.snap(1, to: 2500).value
        await eventually { !tile.offersUndo }
        checks.expect(before && tile.help.tour != nil && !tile.offersUndo,
                      "An open card for a partial Tile loses its Undo once another window has moved")
    }

    @MainActor private static func undoGoneWithAMinimisedWindow(_ checks: CheckList) async {
        for minimised in [0, 1] {
            let tile = await PartialTile()
            defer { tile.scene.fixture.watchers.stop() }
            await tile.open()
            let before = tile.offersUndo, marker = tile.help.tour?.event.undoMarker
            tile.scene.windows.remove(minimised, minimised: true)
            await tile.open()
            let stillLatest = await tile.scene.fixture.service.canUndo(marker)
            checks.expect(before && stillLatest && tile.help.tour != nil && !tile.offersUndo,
                          "A partial Tile's card has no Undo once window \(minimised) is minimised, though nothing moved since")
        }
    }

    /// Asked about a newer Tile while the first card is still finding out whether its Undo is left.
    @MainActor private static func newestRequestWins(_ checks: CheckList) async {
        let tile = await PartialTile()
        defer { tile.scene.fixture.watchers.stop() }
        var newer: HelpEvent?
        tile.scene.fixture.executor.onEvent = { if $0.undoMarker != nil { newer = $0 } }
        _ = await tile.scene.tile().value
        guard let newer else { return checks.expect(false, "A Tile Evenly reports a move that Undo can take back") }
        let shown = CoachController.presented
        tile.help.explainLatest()
        tile.help.record(newer)
        tile.help.explainLatest()
        await eventually { CoachController.presented != shown }
        try? await Task.sleep(for: .milliseconds(200))
        checks.expect(CoachController.presented == shown + 1 && tile.help.tour?.event.id == newer.id,
                      "Of two cards asked for in a row, only the newer one opens")
    }

    /// Window 0 leaves the first display, where 2 fills its space, for the second, where 1 makes room.
    @MainActor private static func snapAcrossDisplays(_ checks: CheckList) async {
        let scene = Outcomes.Scene([Fixture.rect(0, 1920), Fixture.rect(3840, 3840), Fixture.rect(1920, 1920)], secondDisplay: true)
        let fixture = scene.fixture, cycle = HelpEvent.CycleStep(name: "Halves", step: 2, count: 3)
        defer { fixture.watchers.stop() }
        fixture.model.settings.splitRebalancesOnSnap = true
        fixture.watchers.watch(fixture.windows.visible(on: fixture.display.frame, retaining: []), display: fixture.display)
        // Only the snaps: the watchers journal what they do too.
        func latest() -> HelpEvent? { scene.journal.events.last { Outcomes.isSnap($0.kind) } }
        _ = await scene.snap(0, to: 3840, on: fixture.second, cycle: cycle).value
        var named = false
        if case let .snapped(_, frame, neighbours, filled, step) = latest()?.kind {
            named = frame == Fixture.rect(3840, 1920) && neighbours.count == 1 && filled.count == 1 && step == cycle
        }
        checks.expect(named && latest()?.frames == [Fixture.rect(3840, 1920), Fixture.rect(5760, 1920)]
                          && fixture.frame(2) == Fixture.rect(0, 3840),
                      "A cycle's snap to another display names its step and the windows moved on both displays")

        // Away and back to the same place with nothing else moving: the earlier snap's windows are not named again.
        fixture.model.settings.splitRebalancesOnSnap = false
        _ = await scene.snap(0, to: 4000, on: fixture.second).value
        _ = await scene.snap(0, to: 3840, on: fixture.second).value
        var alone = false
        if case let .snapped(_, frame, neighbours, filled, step) = latest()?.kind {
            alone = frame == Fixture.rect(3840, 1920) && neighbours.isEmpty && filled.isEmpty && step == nil
        }
        checks.expect(alone, "A later snap never borrows an earlier one's windows or cycle step")
    }
}

/// Stands in for the card's panels, which would open on the real screen. What a card offers is in `HelpCenter.tour`.
@MainActor final class CoachController {
    var onAction: ((CoachAction) -> Void)?
    var onClose: (() -> Void)?
    var onBrowse: ((Int) -> Void)?
    var onDontShow: (() -> Void)?
    private(set) var isShowing = false
    /// How many cards any controller has shown.
    private(set) static var presented = 0

    func present(step: CoachStep, index: Int, count: Int, event: HelpEvent, display: DisplayContext,
                 presentation: CoachPresentation, keyable: Bool, theme: Theme, appearance: AppearanceMode,
                 canBrowseEarlier: Bool, canBrowseLater: Bool, showsJournalControls: Bool, showsDontShow: Bool) {
        isShowing = true
        Self.presented += 1
    }
    func dismiss(takenAway: Bool = false) { isShowing = false }
}
