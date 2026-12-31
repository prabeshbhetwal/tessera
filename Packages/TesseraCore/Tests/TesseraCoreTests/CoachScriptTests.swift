import CoreGraphics
import Foundation
import Testing
@testable import TesseraCore

@Suite struct CoachScriptTests {
    static let usable = CGRect(x: 0, y: 0, width: 3840, height: 1050)
    static let quarters = HelpEvent.GroupGrid(columns: 2, rows: 2, usesFullHeightSide: false)
    static let halfAndQuarters = HelpEvent.GroupGrid(columns: 2, rows: 2, usesFullHeightSide: true)

    static func event(
        _ kind: HelpEventKind,
        apps: [String] = ["Dia", "Claude", "Codex"],
        fractions: [Double] = [1.0 / 2, 1.0 / 4, 1.0 / 4],
        withSplit: Bool = true,
        groupGrid: HelpEvent.GroupGrid? = nil
    ) -> HelpEvent {
        var x = 0.0
        let frames = fractions.map { f -> CGRect in
            defer { x += f * usable.width }
            return CGRect(x: x, y: 0, width: f * usable.width, height: usable.height)
        }
        let key = SplitKey(display: "d", bundleIDs: apps)
        let split = LearnedSplit(
            key: key,
            slots: apps.map { Slot(bundleID: $0, rect: UnitRect(x: 0, y: 0, width: 1, height: 1)) },
            updated: Date(timeIntervalSince1970: 1_794_052_800))
        return HelpEvent(
            kind: kind, source: .hotkey, displayKey: "d", displayName: "CHG90",
            apps: apps, frames: frames, usable: usable, portrait: false,
            key: key, split: withSplit ? split : nil, previousSplit: nil, undoMarker: 1, groupGrid: groupGrid)
    }

    @Test func tiledWithSplitCopyAndSteps() {
        let steps = CoachScript.steps(for: Self.event(.tiled(usedSplit: true)))
        #expect(steps.count == 3)
        #expect(steps[0].title == "Tiled with your split")
        #expect(steps[0].body == "You taught Tessera this split for Dia, Claude and Codex on 7 Nov: Dia half, the others a quarter each. Tile Evenly keeps it saved.")
        #expect(steps[0].actions == [.next, .tileEvenly, .done])
        #expect(steps[1].waitsForLearn)
        #expect(steps[1].spotlight == .seam)
        #expect(steps[1].body == "Make Dia narrower. Claude and Codex will move with it.")
        #expect(steps[2].title == "Claude and Codex followed")
        #expect(steps[2].actions == [.done, .undoSplitChange])
        #expect(steps[2].body == "Tessera saved this as your new split for these 3 apps. Tile All Windows (⌃⌥T by default) brings it back any time.")
    }

    @Test func tiledWithSplitButNoSplitFallsBackToEqualCopy() {
        let steps = CoachScript.steps(for: Self.event(.tiled(usedSplit: true), withSplit: false))
        #expect(steps[0].title == "Tiled in equal shares")
        #expect(steps.count == 3)
    }

    @Test func tiledEqualSteps() {
        let steps = CoachScript.steps(for: Self.event(.tiled(usedSplit: false)))
        #expect(steps[0].body == "Tessera has no split for Dia, Claude and Codex on CHG90 yet, so each got a third.")
        #expect(steps[0].actions == [.next, .done])
        #expect(steps[2].body.hasPrefix("Tessera saved this as your split for these 3 apps."))
    }

    @Test func compactTileUsesAHalfAndTwoQuartersOrAFourWindowGrid() {
        let three = CoachScript.steps(for: Self.event(.tiled(usedSplit: false), withSplit: false, groupGrid: Self.halfAndQuarters))
        #expect(three == [CoachStep(title: "Tiled in a grid",
                                    body: "Tessera used one full-height half and two quarters to fit 3 windows on CHG90.",
                                    actions: [.done])])
        let four = CoachScript.steps(for: Self.event(.tiled(usedSplit: false), apps: ["Dia", "Claude", "Codex", "Mail"],
                                                     fractions: [0.25, 0.25, 0.25, 0.25], withSplit: false, groupGrid: Self.quarters))
        #expect(four.first?.body == "Tessera used a 2 × 2 grid to fit 4 windows on CHG90.")
    }

    @Test func compactTileEvenlyDescribesTheEmptyQuarterAndKeepsTheSplit() {
        let three = CoachScript.steps(for: Self.event(.tiledEvenly(hasSplit: true), groupGrid: Self.quarters))
        #expect(three.first?.body == "Each window got a quarter, leaving one quarter empty. Your split for these apps is kept for the next Tile All Windows. Adjustments now aren’t saved.")
        let four = CoachScript.steps(for: Self.event(.tiledEvenly(hasSplit: false), apps: ["Dia", "Claude", "Codex", "Mail"],
                                                     fractions: [0.25, 0.25, 0.25, 0.25], withSplit: false, groupGrid: Self.quarters))
        #expect(four.first?.body == "Each window got a quarter in a 2 × 2 grid. Tile Evenly doesn’t save what you change afterwards.")
    }

    @Test func compactWindowJoinDescribesHowRoomWasMade() {
        let joined = CoachScript.steps(for: Self.event(.windowJoined(joined: ["Codex"], usedSplit: false),
                                                       withSplit: false, groupGrid: Self.halfAndQuarters))
        #expect(joined.first?.body.hasPrefix("Codex opened, so Tessera made room using one full-height half and two quarters.") == true)
        #expect(joined.first?.actions == [.done, .undoMove, .openSplitsSettings])
    }

    @Test func largerGroupGridReportsItsOwnDimensionsWithoutAResizeTour() {
        let grid = HelpEvent.GroupGrid(columns: 3, rows: 2, usesFullHeightSide: false)
        let apps = ["Dia", "Claude", "Codex", "Mail", "Calendar"]
        var event = Self.event(.tiled(usedSplit: false), apps: apps,
                               fractions: Array(repeating: 0.2, count: apps.count), withSplit: false, groupGrid: grid)
        let tiled = CoachScript.steps(for: event)
        #expect(tiled == [CoachStep(title: "Tiled in a grid",
                                    body: "Tessera used a 3 × 2 grid to fit 5 windows on CHG90.",
                                    actions: [.done])])

        event.kind = .tiledEvenly(hasSplit: false)
        #expect(CoachScript.steps(for: event).first?.body.hasPrefix("Each window got an equal tile in a 3 × 2 grid.") == true)
        event.kind = .windowJoined(joined: ["Calendar"], usedSplit: false)
        #expect(CoachScript.steps(for: event).first?.body.hasPrefix("Calendar opened, so Tessera made room using a 3 × 2 grid.") == true)
    }

    @Test func rememberedStackKeepsItsSplitWithoutTeachingARowSeam() {
        var event = Self.event(.tiled(usedSplit: true))
        let width = event.usable.width / 2
        let height = event.usable.height
        event.frames = [
            CGRect(x: 0, y: height / 2, width: width, height: height / 2),
            CGRect(x: 0, y: 0, width: width, height: height / 2),
            CGRect(x: width, y: 0, width: width, height: height),
        ]
        for portrait in [false, true] {
            event.portrait = portrait
            let steps = CoachScript.steps(for: event)
            #expect(steps.count == 1)
            #expect(steps.first?.body == "You taught Tessera this split for Dia, Claude and Codex on 7 Nov. Tile Evenly keeps it saved.")
            #expect(steps.first?.actions == [.tileEvenly, .done])
        }
    }

    @Test func noDragTourWhenLearningOrReflowIsOff() {
        let withSplit = CoachScript.steps(for: Self.event(.tiled(usedSplit: true)), dragTour: false)
        #expect(withSplit.count == 1)
        #expect(withSplit[0].actions == [.tileEvenly, .done])
        let equal = CoachScript.steps(for: Self.event(.tiled(usedSplit: false)), dragTour: false)
        #expect(equal.count == 1)
        #expect(equal[0].actions == [.done])
        #expect(!equal.contains { $0.waitsForLearn })
    }

    @Test func oneWindowTileHasOneStep() {
        for used in [true, false] {
            let e = Self.event(.tiled(usedSplit: used), apps: ["Dia"], fractions: [1])
            let steps = CoachScript.steps(for: e)
            #expect(steps.count == 1)
            #expect(steps[0].actions == [.done])
        }
    }

    @Test func otherMoments() {
        let evenlyKept = CoachScript.steps(for: Self.event(.tiledEvenly(hasSplit: true)))
        #expect(evenlyKept.count == 1 && evenlyKept[0].actions == [.done])
        #expect(evenlyKept[0].body == "Each window got a third. Your split for these apps is kept for the next Tile All Windows. Adjustments now aren’t saved.")
        let evenly = CoachScript.steps(for: Self.event(.tiledEvenly(hasSplit: false)))[0]
        #expect(evenly.title == "Tiled evenly")
        #expect(evenly.body == "Each window got a third. Tile Evenly doesn’t save what you change afterwards.")
        let learned = CoachScript.steps(for: Self.event(.splitLearned))[0]
        #expect(learned.actions == [.done, .forgetSplit])
        #expect(learned.body == "Next time Dia, Claude and Codex are on CHG90, Tile All Windows (⌃⌥T by default) puts them back like this.")
        let notLearned = CoachScript.steps(for: Self.event(.splitNotLearned(reason: "Windows overlap")))[0]
        #expect(notLearned.body.hasPrefix("Windows overlap."))
        #expect(notLearned.actions == [.tileAll, .done])
        let partial = CoachScript.steps(for: Self.event(.tilePartial(moved: 2, total: 3, stuck: ["Codex"])))[0]
        #expect(partial.actions == [.undoMove, .done])
        let follow = CoachScript.steps(for: Self.event(.neighboursFollowed(changed: "Dia", followers: ["Claude", "Codex"])))[0]
        #expect(follow.actions == [.done, .undoMove, .openSplitsSettings])
        let grew = CoachScript.steps(for: Self.event(.gapFilled(closed: ["WhatsApp"], filled: ["Dia"], usedSplit: false)))
        #expect(grew.count == 1 && grew[0].actions == [.done, .undoMove, .openSplitsSettings])
        #expect(grew[0].body.hasPrefix("WhatsApp closed, so Dia grew into the space."))
        let deferred = Self.event(.gapLeftOpen(reason: "Another window was in the way."))
        let step = CoachScript.steps(for: deferred)[0]
        #expect(deferred.moment == nil && deferred.isNonEvent)
        #expect(step.body.contains("Another window was in the way.") && step.body.contains("Tile Evenly"))
        #expect(step.actions == [.done, .openSplitsSettings])
        let split = CoachScript.steps(for: Self.event(.gapFilled(closed: ["WhatsApp"], filled: ["Dia"], usedSplit: true)))[0]
        #expect(split.body.contains("went back to your split"))
        let joined = CoachScript.steps(for: Self.event(.windowJoined(joined: ["Codex"], usedSplit: false)))
        #expect(joined.count == 1 && joined[0].actions == [.done, .undoMove, .openSplitsSettings])
        #expect(joined[0].title == "Made room for Codex")
        #expect(joined[0].body.hasPrefix("Codex opened, so each window got"))
        let minimised = CoachScript.steps(for: Self.event(.gapFilled(closed: ["Cursor"], filled: ["Dia"], usedSplit: false, minimised: true)))[0]
        #expect(minimised.body.hasPrefix("Cursor was minimised, so Dia grew into the space."))
        let restored = CoachScript.steps(for: Self.event(.windowJoined(joined: ["Cursor"], usedSplit: true, restored: true)))[0]
        #expect(restored.body.hasPrefix("Cursor came back, so"))
        let reserved = CoachScript.steps(for: Self.event(.windowJoined(joined: ["Cursor"], usedSplit: false, restored: true)))[0]
        #expect(reserved.body.hasPrefix("Cursor came back, so Tessera made room in the tiled group."))
        let rejoined = CoachScript.steps(for: Self.event(.windowJoined(joined: ["Codex"], usedSplit: true)))[0]
        #expect(rejoined.body.contains("went back to your split"))
        let gone = CoachScript.steps(for: Self.event(.splitForgotten))
        #expect(gone.count == 1 && gone[0].actions == [.undoSplitChange, .done])
        #expect(CoachScript.forgotten(Self.event(.splitForgotten)) == gone[0])
    }

    @Test func noExclamationMarksAnywhere() {
        let kinds: [HelpEventKind] = [
            .tiled(usedSplit: true), .tiled(usedSplit: false),
            .tiledEvenly(hasSplit: true), .tiledEvenly(hasSplit: false),
            .tilePartial(moved: 1, total: 3, stuck: ["A", "B"]), .tilePartial(moved: 1, total: 2, stuck: []),
            .neighboursFollowed(changed: "Dia", followers: ["Claude"]),
            .gapFilled(closed: ["WhatsApp"], filled: ["Dia"], usedSplit: false),
            .gapFilled(closed: ["WhatsApp"], filled: [], usedSplit: true),
            .windowJoined(joined: ["Codex"], usedSplit: false), .windowJoined(joined: ["Codex"], usedSplit: true),
            .splitLearned, .splitNotLearned(reason: "Windows overlap"), .splitForgotten,
        ]
        for kind in kinds {
            for step in CoachScript.steps(for: Self.event(kind)) {
                #expect(!step.title.contains("!") && !step.body.contains("!"))
            }
        }
    }

    @Test func actionLabels() {
        #expect(CoachAction.undoMove.label == "Undo")
        #expect(CoachAction.undoSplitChange.label == "Undo")
        #expect(CoachAction.next.label == "Show Me More")
    }

    // MARK: CoachCopy

    @Test func listJoins() {
        #expect(CoachCopy.list([]) == "")
        #expect(CoachCopy.list(["A"]) == "A")
        #expect(CoachCopy.list(["A", "B"]) == "A and B")
        #expect(CoachCopy.list(["Chrome", "Chrome", "Codex"]) == "Chrome, Chrome and Codex")
    }

    @Test func shareWords() {
        #expect(CoachCopy.share(0.5) == "half")
        #expect(CoachCopy.share(0.34) == "a third")
        #expect(CoachCopy.share(0.41) == "41%")
        #expect(CoachCopy.share(0.25) == "a quarter")
        #expect(CoachCopy.share(2.0 / 3) == "two thirds")
        #expect(CoachCopy.share(0.75) == "three quarters")
        #expect(CoachCopy.equalShare(2) == "half")
        #expect(CoachCopy.equalShare(6) == "a sixth")
        #expect(CoachCopy.equalShare(7) == "an equal share")
    }

    @Test func mixedShares() {
        let e = Self.event(.splitLearned, fractions: [1.0 / 2, 1.0 / 3, 1.0 / 6])
        #expect(CoachCopy.shares(apps: e.apps, frames: e.frames, usable: e.usable, portrait: false)
            == "Dia half, Claude a third, Codex 17%")
    }

    @Test func portraitUsesHeight() {
        let usable = CGRect(x: 0, y: 0, width: 1000, height: 2000)
        let frames = [CGRect(x: 0, y: 0, width: 1000, height: 1000), CGRect(x: 0, y: 1000, width: 1000, height: 1000)]
        #expect(CoachCopy.shares(apps: ["A", "B"], frames: frames, usable: usable, portrait: true) == "A half, B half")
    }

    @Test func dayHasNoPeriod() {
        let sydney = TimeZone(identifier: "Australia/Sydney")!
        #expect(CoachCopy.day(Date(timeIntervalSince1970: 1_794_052_800), timeZone: sydney) == "7 Nov")
    }

    @Test func tryItBodyFollowsOrientation() {
        var portrait = Self.event(.tiled(usedSplit: true), apps: ["Dia", "Claude"], fractions: [0.5, 0.5])
        portrait.portrait = true
        portrait.usable = CGRect(x: 0, y: 0, width: 1000, height: 2000)
        portrait.frames = [
            CGRect(x: 0, y: 1000, width: 1000, height: 1000),
            CGRect(x: 0, y: 0, width: 1000, height: 1000),
        ]
        #expect(CoachScript.steps(for: portrait).dropFirst().first?.body == "Make Dia shorter. Claude will move with it.")
    }

    @Test func equalThreeWaySharesAndCustomTileShortcutCopy() {
        let e = Self.event(.splitLearned, fractions: [1.0 / 3, 1.0 / 3, 1.0 / 3])
        #expect(CoachCopy.shares(apps: e.apps, frames: e.frames, usable: e.usable, portrait: false) == "a third each")
        let custom = CoachScript.steps(for: e, tileShortcut: "⌘⇧T")[0]
        #expect(custom.body.contains("Tile All Windows (⌘⇧T)"))
        let unbound = CoachScript.steps(for: e, tileShortcut: nil)[0]
        #expect(unbound.body.contains("Tile All Windows puts them back"))
        #expect(!unbound.body.contains("("))
    }
}
