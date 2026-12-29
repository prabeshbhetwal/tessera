import CoreGraphics
import Foundation
import Testing
import TesseraCore

/// What counts as settled, and what a display change or a restart must not overwrite.
@Suite struct DeskTrackerTests {
    private let main = LayoutFixtures.main, side = LayoutFixtures.side
    private var left: CGRect { LayoutFixtures.half(.leftHalf, main) }
    private var right: CGRect { LayoutFixtures.half(.rightHalf, main) }
    private var far: CGRect { LayoutFixtures.half(.maximize, side) }
    private let loose = CGRect(x: 300, y: 300, width: 400, height: 300)

    /// Runs looks in order, storing what each one says to remember, as the app does.
    private struct Desk {
        var tracker = DeskTracker()
        var memory = DeskMemory(session: "boot")
        var minute = 0.0
        var changes = 0

        @discardableResult
        mutating func look(_ minutes: Double, _ windows: [OpenWindow], _ displays: [DisplayContext],
                           hidden: [OpenWindow] = []) -> DeskTracker.Outcome {
            minute += minutes
            let outcome = tracker.look(at: windows, existing: Set((windows + hidden).compactMap(\.identity)),
                                       displays: displays, changes: changes, memory: memory,
                                       now: Date(timeIntervalSinceReferenceDate: minute * 60))
            if let desk = outcome.desk { memory.record(desk) }
            return outcome
        }

        func frame(_ app: String, on displays: [DisplayContext]) -> CGRect? {
            guard let place = memory.desk(for: DeskMemory.key(for: displays))?.windows
                .first(where: { $0.place.bundleID == app })?.place else { return nil }
            return displays.first { $0.id.storageKey == place.display }.map(place.frame(on:))
        }
    }

    @Test func remembersOnlyOnceNothingHasMovedForTenMinutes() {
        var desk = Desk()
        let first = desk.look(0, [LayoutFixtures.window("editor", 1, left)], [main])
        #expect(first.desk == nil)
        #expect(first.next == DeskTracker.settleTime)
        desk.look(9, [LayoutFixtures.window("editor", 1, right)], [main])
        #expect(desk.look(5, [LayoutFixtures.window("editor", 1, right)], [main]).desk == nil)
        let settled = desk.look(5, [LayoutFixtures.window("editor", 1, right)], [main])
        #expect(settled.desk?.windows.count == 1)
        #expect(settled.next == nil)
        #expect(desk.frame("editor", on: [main]).map { WindowPlace.matches($0, right) } == true)
        // The same arrangement again writes nothing.
        #expect(desk.look(30, [LayoutFixtures.window("editor", 1, right)], [main]).desk == nil)
    }

    @Test func unpluggingADisplayDoesNotOverwriteEitherArrangement() {
        var desk = Desk()
        let both = [main, side]
        let docked = [LayoutFixtures.window("editor", 1, left), LayoutFixtures.window("browser", 2, far)]
        desk.look(0, docked, both)
        desk.look(10, docked, both)
        // macOS throws both windows onto the remaining display, and they stay there for hours.
        let thrown = [LayoutFixtures.window("editor", 1, loose), LayoutFixtures.window("browser", 2, loose)]
        desk.changes += 1
        for _ in 0..<4 { #expect(desk.look(30, thrown, [main]).desk == nil) }
        // Plugged in again, with the windows still in a heap.
        desk.changes += 1
        for _ in 0..<4 { #expect(desk.look(30, thrown, both).desk == nil) }
        #expect(desk.frame("browser", on: both).map { WindowPlace.matches($0, far) } == true)
        #expect(desk.memory.desks.count == 1)
    }

    @Test func aDisplayThatLeftAndCameBackBetweenLooksIsNoticed() {
        var desk = Desk()
        let docked = [LayoutFixtures.window("editor", 1, left), LayoutFixtures.window("browser", 2, far)]
        desk.look(0, docked, [main, side])
        desk.look(10, docked, [main, side])
        desk.changes += 2
        let heap = [LayoutFixtures.window("editor", 1, loose), LayoutFixtures.window("browser", 2, loose)]
        desk.look(5, heap, [main, side])
        #expect(desk.look(20, heap, [main, side]).desk == nil)
    }

    @Test func afterADisplayChangeOnlyWindowsMovedSinceAreRemembered() {
        var desk = Desk()
        let docked = [LayoutFixtures.window("editor", 1, left), LayoutFixtures.window("browser", 2, right)]
        desk.look(0, docked, [main, side])
        desk.look(10, docked, [main, side])
        desk.changes += 1
        let heap = LayoutFixtures.window("browser", 2, loose)
        desk.look(1, [LayoutFixtures.window("editor", 1, loose), heap], [main, side])
        desk.look(5, [LayoutFixtures.window("editor", 1, far), heap], [main, side])
        desk.look(10, [LayoutFixtures.window("editor", 1, far), heap], [main, side])
        #expect(desk.frame("editor", on: [main, side]).map { WindowPlace.matches($0, far) } == true)
        #expect(desk.frame("browser", on: [main, side]).map { WindowPlace.matches($0, right) } == true)
    }

    @Test func aWindowThatWasAwayWhenTheDisplayLeftIsNotTrustedWhenItAppears() {
        var desk = Desk()
        let editor = LayoutFixtures.window("editor", 1, left), browser = LayoutFixtures.window("browser", 2, far)
        desk.look(0, [editor, browser], [main, side])
        desk.look(10, [editor, browser], [main, side])
        desk.changes += 2
        let thrown = LayoutFixtures.window("browser", 2, loose)
        desk.look(1, [editor], [main, side], hidden: [thrown])
        desk.look(5, [editor, thrown], [main, side])
        // Minimised for a while and back again: still nobody's choice.
        desk.look(20, [editor], [main, side], hidden: [thrown])
        desk.look(5, [editor, thrown], [main, side])
        desk.look(20, [editor, thrown], [main, side])
        #expect(desk.frame("browser", on: [main, side]).map { WindowPlace.matches($0, far) } == true)
    }

    @Test func aWindowMinimisedOrElsewhereKeepsItsPlaceAndAClosedOneIsForgotten() {
        var desk = Desk()
        let editor = LayoutFixtures.window("editor", 1, left), browser = LayoutFixtures.window("browser", 2, right)
        desk.look(0, [editor, browser], [main])
        desk.look(10, [editor, browser], [main])
        desk.look(20, [editor], [main], hidden: [browser])
        #expect(desk.frame("browser", on: [main]) != nil)
        desk.look(20, [editor], [main])
        #expect(desk.frame("browser", on: [main]) == nil)
        #expect(desk.frame("editor", on: [main]) != nil)
    }

    @Test func afterARestartReopenedWindowsDoNotReplaceTheirPlaces() throws {
        var desk = Desk()
        let windows = [LayoutFixtures.window("editor", 1, left), LayoutFixtures.window("mail", 2, right)]
        desk.look(0, windows, [main])
        desk.look(10, windows, [main])
        // Written, read back in a new session, then the apps open one after the other where macOS puts them.
        let bytes = try JSONEncoder().encode(desk.memory)
        desk.memory = try #require(DeskMemory.decode(bytes, session: "next boot"))
        desk.tracker = DeskTracker()
        #expect(desk.memory.desks[0].windows.allSatisfy { $0.identity == nil })
        let editor = LayoutFixtures.window("editor", 1, loose, pid: 50), mail = LayoutFixtures.window("mail", 2, loose, pid: 51)
        desk.look(1, [editor], [main])
        desk.look(3, [editor, mail], [main])
        desk.look(30, [editor, mail], [main])
        #expect(desk.frame("editor", on: [main]).map { WindowPlace.matches($0, left) } == true)
        #expect(desk.frame("mail", on: [main]).map { WindowPlace.matches($0, right) } == true)
        // Once the person moves one, it counts.
        let moved = LayoutFixtures.window("mail", 2, left, pid: 51)
        desk.look(1, [editor, moved], [main])
        desk.look(10, [editor, moved], [main])
        #expect(desk.frame("mail", on: [main]).map { WindowPlace.matches($0, left) } == true)
    }

    @Test func aDamagedOrNewerFileIsNotReadAndBadPlacesAreDropped() throws {
        #expect(DeskMemory.decode(Data("{".utf8), session: "a") == nil)
        #expect(DeskMemory.decode(Data(#"{"version":9,"session":"a","desks":[]}"#.utf8), session: "a") == nil)
        var bad = LayoutFixtures.saved("editor", 1, left, main)
        bad.place.rect.width = -3
        let good = LayoutFixtures.saved("mail", 2, right, main)
        let memory = DeskMemory(session: "a", desks: [
            SavedDesk(displays: ["one"], windows: [bad, good], updated: Date()),
            SavedDesk(displays: ["two"], windows: [bad], updated: Date()),
        ])
        let read = try #require(DeskMemory.decode(JSONEncoder().encode(memory), session: "a"))
        #expect(read.desks.count == 1)
        #expect(read.desks[0].windows == [good])
    }

    @Test func remembersALimitedNumberOfDesks() {
        var memory = DeskMemory(session: "a")
        for index in 0..<(DeskMemory.capacity + 3) {
            memory.record(SavedDesk(displays: ["\(index)"], windows: [], updated: Date()))
        }
        #expect(memory.desks.count == DeskMemory.capacity)
        #expect(memory.desk(for: ["0"]) == nil)
        #expect(memory.desk(for: ["10"]) != nil)
    }
}
