import CoreGraphics
import Testing
import TesseraCore

@Suite struct ArrangePlanTests {
    private let main = LayoutFixtures.main, side = LayoutFixtures.side
    private var left: CGRect { LayoutFixtures.half(.leftHalf, main) }
    private var right: CGRect { LayoutFixtures.half(.rightHalf, main) }
    private let loose = CGRect(x: 300, y: 300, width: 400, height: 300)

    // MARK: Named layouts

    @Test func twoWindowsOfOneAppTakeTheNearestPlacesAndNeverSwap() {
        let places = [LayoutFixtures.place("editor", left, main), LayoutFixtures.place("editor", right, main)]
        // The front window is on the right already, so it must not be sent to the first place in the list.
        let nearRight = right.offsetBy(dx: -60, dy: 0), nearLeft = left.offsetBy(dx: 60, dy: 0)
        let plan = ArrangePlan.layout(places, windows: [
            LayoutFixtures.window("editor", 1, nearRight), LayoutFixtures.window("editor", 2, nearLeft),
        ], displays: [main], running: LayoutFixtures.running)
        #expect(plan.skips.isEmpty)
        #expect(plan.moves.first { $0.window == 0 }.map { WindowPlace.matches($0.goal, right) } == true)
        #expect(plan.moves.first { $0.window == 1 }.map { WindowPlace.matches($0.goal, left) } == true)

        let again = ArrangePlan.layout(places, windows: [
            LayoutFixtures.window("editor", 2, left), LayoutFixtures.window("editor", 1, right),
        ], displays: [main], running: LayoutFixtures.running)
        #expect(again.moves.isEmpty)
        #expect(again.settled.count == 2)
    }

    @Test func aWindowAlreadyInPlaceKeepsItAndTheFrontMostOfTheRestMoves() {
        let places = [LayoutFixtures.place("editor", left, main), LayoutFixtures.place("editor", right, main)]
        let plan = ArrangePlan.layout(places, windows: [
            LayoutFixtures.window("editor", 1, loose), LayoutFixtures.window("editor", 2, right.offsetBy(dx: -9, dy: 0)),
            LayoutFixtures.window("editor", 3, left),
        ], displays: [main], running: LayoutFixtures.running)
        #expect(plan.settled == [2])
        #expect(plan.moves.map(\.window) == [0])
    }

    @Test func saysWhyAWindowIsMissing() {
        let places = ["editor", "editor", "mail", "closed"].map { LayoutFixtures.place($0, left, main) }
        let plan = ArrangePlan.layout(places, windows: [LayoutFixtures.window("editor", 1, loose)],
                                      displays: [main], running: LayoutFixtures.running)
        #expect(plan.moves.count == 1)
        #expect(plan.skips == [.fewerWindows("editor"), .noWindow("mail"), .notOpen("closed")])
    }

    @Test func aMissingDisplaySkipsItsWindowsAndLeavesThemAlone() {
        let places = [LayoutFixtures.place("editor", left, main),
                      LayoutFixtures.place("browser", LayoutFixtures.half(.maximize, side), side)]
        let plan = ArrangePlan.layout(places, windows: [
            LayoutFixtures.window("editor", 1, loose), LayoutFixtures.window("browser", 2, loose),
        ], displays: [main], running: LayoutFixtures.running)
        #expect(plan.moves.map(\.window) == [0])
        #expect(plan.skips == [.displayMissing("browser")])
    }

    @Test func aLayoutFromOneDisplayFitsTheOnlyOneConnected() throws {
        let places = [LayoutFixtures.place("editor", LayoutFixtures.half(.rightHalf, side), side)]
        let windows = [LayoutFixtures.window("editor", 1, loose)]
        let alone = ArrangePlan.layout(places, windows: windows, displays: [main], running: LayoutFixtures.running)
        let move = try #require(alone.moves.first)
        #expect(WindowPlace.matches(move.goal, right))
        #expect(move.display == main.id.storageKey)
        // With two other displays connected there is no telling which was meant.
        let third = LayoutFixtures.display(3, CGRect(x: -900, y: 0, width: 900, height: 900))
        let two = ArrangePlan.layout(places, windows: windows, displays: [main, third], running: LayoutFixtures.running)
        #expect(two.moves.isEmpty)
        #expect(two.skips == [.displayMissing("editor")])
    }

    @Test func aWindowThatMayBelongOnAMissingDisplayStaysWhereItIs() {
        let places = [LayoutFixtures.place("editor", left, main),
                      LayoutFixtures.place("editor", LayoutFixtures.half(.maximize, side), side)]
        let one = ArrangePlan.layout(places, windows: [LayoutFixtures.window("editor", 1, loose)],
                                     displays: [main], running: LayoutFixtures.running)
        #expect(one.moves.isEmpty)
        #expect(one.skips == [.displayMissing("editor"), .unsure("editor")])
        // One is in its place, so the other can only be the missing display's.
        let home = ArrangePlan.layout(places, windows: [LayoutFixtures.window("editor", 1, loose), LayoutFixtures.window("editor", 2, left)],
                                      displays: [main], running: LayoutFixtures.running)
        #expect(home.settled == [1])
        #expect(home.skips == [.displayMissing("editor")])
    }

    @Test func leavingAnAppOutDoesNotMakeATwoDisplayLayoutFitOne() {
        let places = [LayoutFixtures.place("editor", LayoutFixtures.half(.leftHalf, side), side),
                      LayoutFixtures.place("mail", left, main)]
        let third = LayoutFixtures.display(3, CGRect(x: 0, y: 0, width: 900, height: 900))
        let plan = ArrangePlan.layout(places, windows: [LayoutFixtures.window("editor", 1, loose)], displays: [third],
                                      running: LayoutFixtures.running, excluding: ["mail"])
        #expect(plan.moves.isEmpty)
        #expect(plan.skips == [.displayMissing("editor")])
    }

    // MARK: Restore My Desk

    private func desk(_ saved: [SavedDesk.Window], _ windows: [OpenWindow], away: Set<OpenWindow.Identity> = [],
                      several: Set<String> = [], starts: [Int32: Double] = LayoutFixtures.starts) -> ArrangePlan {
        ArrangePlan.desk(saved, windows: windows, displays: [main, side], running: LayoutFixtures.running,
                         starts: starts, away: away,
                         several: several)
    }

    @Test func windowNumbersTellTwoWindowsOfOneAppApart() {
        let plan = desk([LayoutFixtures.saved("editor", 1, left, main), LayoutFixtures.saved("editor", 2, right, main)],
                        [LayoutFixtures.window("editor", 2, left), LayoutFixtures.window("editor", 1, right)])
        #expect(plan.skips.isEmpty)
        #expect(plan.moves.first { $0.window == 0 }.map { WindowPlace.matches($0.goal, right) } == true)
        #expect(plan.moves.first { $0.window == 1 }.map { WindowPlace.matches($0.goal, left) } == true)
    }

    @Test func neverGuessesBetweenTwoWindowsAfterARestart() {
        let saved = [LayoutFixtures.saved("editor", nil, left, main), LayoutFixtures.saved("mail", nil, right, main)]
        let plan = desk(saved, [LayoutFixtures.window("editor", 5, loose), LayoutFixtures.window("editor", 6, loose),
                                LayoutFixtures.window("mail", 7, loose)])
        #expect(plan.moves.map(\.window) == [2])
        #expect(plan.skips == [.unsure("editor")])
        // Two were remembered and one is open: still a guess.
        let pair = [LayoutFixtures.saved("editor", nil, left, main), LayoutFixtures.saved("editor", nil, right, main)]
        #expect(desk(pair, [LayoutFixtures.window("editor", 5, loose)]).moves.isEmpty)
        // The app's other window is minimised, so the one here may not be the one remembered.
        #expect(desk([saved[1]], [LayoutFixtures.window("mail", 7, loose)], several: ["mail"]).skips == [.unsure("mail")])
    }

    @Test func aRememberedWindowThatIsAwayIsNotReplacedByAnother() {
        let saved = [LayoutFixtures.saved("editor", 1, left, main)]
        let other = LayoutFixtures.window("editor", 9, loose)
        let away: Set = [OpenWindow.Identity(pid: 10, windowID: 1)]
        let elsewhere = desk(saved, [other], away: away)
        #expect(elsewhere.moves.isEmpty)
        #expect(elsewhere.away == 1)
        #expect(elsewhere.skips.isEmpty)
    }

    @Test func whileAnAppIsStillRunningOnlyTheSameWindowNumberMatches() {
        let saved = [LayoutFixtures.saved("editor", 1, left, main)], other = LayoutFixtures.window("editor", 9, loose)
        let another = desk(saved, [other])
        #expect(another.moves.isEmpty)
        #expect(another.skips == [.unsure("editor")])
        // The app has started again, so its only window now is its only window then.
        #expect(desk(saved, [other], starts: [10: 200]).moves.count == 1)
        #expect(desk(saved, [other], several: ["editor"], starts: [10: 200]).skips == [.unsure("editor")])
        // Nobody can say when the process started, so it may be the same one.
        #expect(desk(saved, [other], starts: [:]).skips == [.unsure("editor")])
        // One of two windows closed, and the other is still known.
        let pair = saved + [LayoutFixtures.saved("editor", 2, right, main)]
        let one = desk(pair, [LayoutFixtures.window("editor", 1, loose)])
        #expect(one.moves.count == 1)
        #expect(one.skips == [.fewerWindows("editor")])
    }

    @Test func aNumberUsedAgainByALaterProcessIsNotAMatch() {
        let pair = [LayoutFixtures.saved("editor", 1, left, main), LayoutFixtures.saved("editor", 2, right, main)]
        let open = [LayoutFixtures.window("editor", 1, loose), LayoutFixtures.window("editor", 2, loose)]
        #expect(desk(pair, open).moves.count == 2)
        #expect(desk(pair, open, starts: [10: 200]).moves.isEmpty)
    }

    @Test func aReusedNumberOfAnotherAppIsNotAMatch() {
        let plan = desk([LayoutFixtures.saved("editor", 1, left, main)], [LayoutFixtures.window("browser", 1, loose)])
        #expect(plan.moves.isEmpty)
        #expect(plan.skips == [.noWindow("editor")])
    }

    // MARK: Wording

    @Test func messagesSayWhatWasSkipped() {
        let name: (String) -> String = { $0.capitalized }
        func say(_ subject: ArrangeReport.Subject, _ moved: Int, _ settled: Int, _ skips: [PlaceSkip] = []) -> String {
            ArrangeReport(subject: subject, moved: moved, settled: settled, skips: skips).message(appName: name)
        }
        #expect(say(.desk, 5, 2, [.notOpen("preview")]) == "7 of 8 windows back in place · 1 skipped: Preview isn’t open")
        #expect(say(.desk, 8, 0) == "8 windows back in place")
        // Too long for its one line: What Just Happened? has the reasons.
        #expect(say(.desk, 2, 0, [.unsure("system preferences"), .notOpen("activity monitor")])
            == "2 of 4 windows back in place · 2 skipped")
        #expect(ArrangeReport(subject: .desk, moved: 0, settled: 0, skips: [], away: 2).headline
            == "Nothing to restore on this desktop")
        // Only windows that moved count, and a press that moved none says so.
        #expect(say(.desk, 0, 3, [.refused("mail")]) == "Nothing moved, 3 of 4 windows already in place · 1 skipped: Mail wouldn’t move")
        #expect(say(.layout("Coding"), 0, 0, [.held("mail")]) == "Coding: nothing moved · 1 skipped: Mail was being moved")
        var old = ArrangeReport(subject: .desk, moved: 5, settled: 2, skips: [.notOpen("preview")], from: "Mon 9:40 am")
        #expect(old.message(appName: name) == "Desk from Mon 9:40 am: 7 of 8 windows back in place · 1 skipped: Preview isn’t open")
        old = ArrangeReport(subject: .desk, moved: 0, settled: 0, skips: [], from: "9:40 am", oldest: .inPlace)
        #expect(old.message(appName: name) == "Already at the oldest desk Tessera remembers, from 9:40 am")
        // A window kept refusing, so the screen never was that desk.
        old.oldest = .notReached
        #expect(old.message(appName: name) == "No desk older than the one from 9:40 am")
        #expect(say(.desk, 0, 8) == "Everything is already in place")
        #expect(say(.desk, 0, 0, [.unsure("safari"), .unsure("safari")])
            == "Nothing moved · 2 skipped: can’t tell Safari’s windows apart")
        #expect(say(.layout("Coding"), 1, 0) == "Coding: 1 window in place")
        #expect(say(.layout("Coding"), 3, 0, [.notOpen("a"), .noWindow("b"), .displayMissing("c")])
            == "Coding: 3 of 6 windows in place · 3 skipped")
    }

    @Test func theCardListsEveryReasonAndOffersUndoOnlyForAMove() {
        var report = ArrangeReport(subject: .desk, moved: 2, settled: 1, skips: [.notOpen("a"), .noWindow("b"), .unsure("c")])
        func card(marker: Int?) -> CoachStep {
            let event = HelpEvent(kind: .arranged(report, reasons: report.reasons { $0.uppercased() }), source: .menu,
                                  displayKey: "", displayName: "", apps: [], frames: [], usable: .zero, portrait: false,
                                  key: nil, split: nil, previousSplit: nil, undoMarker: marker)
            return CoachScript.steps(for: event)[0]
        }
        #expect(card(marker: 4).body == "Tessera moved 2 windows back. 1 was already there. "
            + "Skipped 3: A isn’t open, B has no window here, can’t tell C’s windows apart.")
        #expect(card(marker: 4).actions == [.done, .undoMove])
        #expect(card(marker: nil).actions == [.done])
        report.from = "9:40 am"
        #expect(card(marker: 4).body.contains("Restore My Desk again goes back one further."))
        report.triesAgain = true
        #expect(card(marker: 4).body.contains("Restore My Desk again gives the windows that wouldn’t move one more try."))
    }
}
