import CoreGraphics
import Foundation
import Testing
@testable import TesseraCore

/// Commands that stopped early say why, stay behind the command that took over, and never offer an Undo that has nothing
/// to undo (PRO-178).
@Suite struct HelpStopEventTests {
    private func event(_ kind: HelpEventKind, at seconds: Double = 0, undoMarker: Int? = nil) -> HelpEvent {
        HelpEvent(kind: kind, source: .hotkey, date: Date(timeIntervalSince1970: seconds), displayKey: "d", displayName: "CHG90",
                  apps: [], frames: [], usable: .zero, portrait: false, key: nil, split: nil, previousSplit: nil,
                  undoMarker: undoMarker)
    }

    private func step(_ kind: HelpEventKind) -> CoachStep { CoachScript.steps(for: event(kind))[0] }

    @Test func eachReasonHasItsOwnWords() {
        #expect(step(.stopped(.tile, .undone))
            == CoachStep(title: "Tiling didn’t finish", body: "Undo stopped it, and no windows moved.", actions: [.done]))
        #expect(step(.undone(windows: 3, stoppedTile: true))
            == CoachStep(title: "Tiling didn’t finish", body: "Undo stopped it partway and put 3 windows back where they were.",
                         actions: [.done]))
        #expect(step(.stopped(.snap(app: "Notes"), .overtaken))
            == CoachStep(title: "Notes didn’t finish moving", body: "A newer command took over.", actions: [.done]))
        #expect(step(.stopped(.undo, .failed("Couldn’t restore Notes")))
            == CoachStep(title: "Undo didn’t finish", body: "Couldn’t restore Notes.", actions: [.done]))
        #expect(step(.stopped(.tile, .failed("Display or Space changed; try again"))).body == "Display or Space changed; try again.")
        #expect(CoachCopy.sentence("Choose this action from the menu bar.") == "Choose this action from the menu bar.")
    }

    @Test func undoNamesTheWindowsThatStayed() {
        #expect(step(.undone(windows: 1, left: ["Notes"])).body == "Tessera put the window back where it was. Notes wasn’t moved back.")
        #expect(step(.undone(windows: 2, stoppedTile: true, left: ["Notes", "Dia"])).body
            == "Undo stopped it partway and put 2 windows back where they were. Notes and Dia weren’t moved back.")
    }

    @Test func undoNeverClaimsAWindowItDidNotMove() {
        #expect(step(.undone(windows: 0)).body == "Nothing had to move: everything was already back where it was.")
        #expect(step(.undone(windows: 0, left: ["Notes"])).body == "Notes wasn’t moved back.")
        #expect(step(.undone(windows: 0, stoppedTile: true, left: ["Notes"])).body == "Undo stopped it partway. Notes wasn’t moved back.")
        #expect(step(.stopped(.snap(app: "Notes"), .undone))
            == CoachStep(title: "Notes didn’t finish moving", body: "Undo stopped it, and no windows moved.", actions: [.done]))
    }

    @Test func redoSaysWhatItMoved() {
        #expect(step(.redone(windows: 1)) == CoachStep(
            title: "Last move redone", body: "Tessera moved the window back to where it was before Undo.", actions: [.done]))
        #expect(step(.redone(windows: 3, left: ["Notes"])).body
            == "Tessera moved 3 windows back to where they were before Undo. Notes isn’t back in place.")
        #expect(step(.redone(windows: 0, left: ["Notes", "Dia"])).body == "Notes and Dia aren’t back in place.")
        #expect(step(.stopped(.redo, .failed("Couldn’t redo the move for Notes")))
            == CoachStep(title: "Redo didn’t finish", body: "Couldn’t redo the move for Notes.", actions: [.done]))
        #expect(event(.redone(windows: 1)).moment == nil)
    }

    @Test func aStoppedCommandNeverShowsATip() {
        var policy = CoachPolicy()
        let context = CoachContext(ringOpen: false, mouseDown: false, secondsSinceTyping: 10, coachShowing: false, now: Date())
        #expect(policy.presentation(for: event(.stopped(.tile, .overtaken)), help: HelpSettings(), previousTile: nil, context: context) == nil)
    }

    @Test func aCommandThatWasTakenOverStaysBehindTheNewerOne() {
        var journal = HelpJournal()
        let older = event(.undone(windows: 1), at: 1), newer = event(.undone(windows: 2), at: 5)
        let overtaken = event(.stopped(.tile, .overtaken), at: 3)
        [older, newer, overtaken].forEach { journal.record($0) }
        #expect(journal.events.map(\.id) == [older.id, overtaken.id, newer.id])
        // Any other stop is the latest thing that happened, whatever the clock says.
        let refused = event(.stopped(.tile, .failed("x")), at: 2)
        journal.record(refused)
        #expect(journal.latest?.id == refused.id)
    }

    @Test func undoIsOfferedOnlyWithSomethingToUndo() {
        let kinds: [HelpEventKind] = [
            .tilePartial(moved: 0, total: 2, stuck: ["Notes", "Dia"]), .neighboursFollowed(changed: "Notes", followers: ["Dia"]),
            .gapFilled(closed: ["Notes"], filled: ["Dia"], usedSplit: false), .windowJoined(joined: ["Notes"], usedSplit: false),
            .lastWindow(app: "Notes", personalised: false),
        ]
        for kind in kinds {
            let without = CoachScript.steps(for: event(kind))[0], with = CoachScript.steps(for: event(kind, undoMarker: 4))[0]
            #expect(!without.actions.contains(.undoMove) && !without.body.contains("Undo"))
            #expect(with.actions.contains(.undoMove))
            // Another window has moved since: the button could only fail.
            #expect(CoachScript.steps(for: event(kind, undoMarker: 4), canUndoMove: false)[0] == without)
        }
    }
}
