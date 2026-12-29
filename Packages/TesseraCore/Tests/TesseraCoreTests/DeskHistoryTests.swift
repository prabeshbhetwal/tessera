import CoreGraphics
import Foundation
import Testing
import TesseraCore

/// The last few settled arrangements, and which one a press of Restore My Desk goes to.
@Suite struct DeskHistoryTests {
    private let main = LayoutFixtures.main
    private var left: CGRect { LayoutFixtures.half(.leftHalf, main) }
    private var right: CGRect { LayoutFixtures.half(.rightHalf, main) }
    private let loose = CGRect(x: 300, y: 300, width: 400, height: 300)

    private func desk(_ minute: Double, _ windows: [SavedDesk.Window]) -> SavedDesk {
        SavedDesk(id: "\(Int(minute))", displays: DeskMemory.key(for: [main]) ?? [], windows: windows,
                  updated: Date(timeIntervalSinceReferenceDate: minute * 60))
    }

    private func editor(at x: CGFloat, _ id: UInt32 = 1) -> SavedDesk.Window {
        LayoutFixtures.saved("editor", id, CGRect(x: x, y: 100, width: 600, height: 500), main)
    }

    @Test func keepsTheLastFiveThatReallyDiffer() {
        var memory = DeskMemory(session: "a")
        for index in 0..<7 { memory.record(desk(Double(index), [editor(at: CGFloat(100 + index * 100))])) }
        let history = memory.history(for: DeskMemory.key(for: [main]))
        #expect(history.map(\.id) == ["6", "5", "4", "3", "2"])
        // Another set of displays has its own.
        memory.record(SavedDesk(displays: ["other"], windows: [editor(at: 100)], updated: Date()))
        #expect(memory.history(for: DeskMemory.key(for: [main])).count == DeskMemory.historyCapacity)
        #expect(memory.history(for: ["other"]).count == 1)
    }

    @Test func aSmallNudgeOrAnotherWindowRefreshesTheNewest() {
        var memory = DeskMemory(session: "a")
        memory.record(desk(1, [editor(at: 500)]))
        memory.record(desk(2, [editor(at: 200)]))
        memory.record(desk(3, [editor(at: 210), LayoutFixtures.saved("mail", 4, loose, main)]))
        let history = memory.history(for: DeskMemory.key(for: [main]))
        #expect(history.map(\.id) == ["2", "1"])
        #expect(history[0].windows.count == 2)
        #expect(history[0].updated == Date(timeIntervalSinceReferenceDate: 180))
        memory.record(desk(4, [editor(at: 240)]))
        #expect(memory.history(for: DeskMemory.key(for: [main])).map(\.id) == ["4", "2", "1"])
    }

    @Test func aNewWindowOfARunningAppIsNotAnOldOneThatMoved() {
        #expect(!desk(2, [editor(at: 900, 2)]).differs(from: desk(1, [editor(at: 100, 1)])))
        // The app has started again, so its window is compared with the one it had.
        let reopened = LayoutFixtures.saved("editor", 2, loose, main, pid: 50)
        #expect(desk(2, [reopened]).differs(from: desk(1, [editor(at: 100, 1)])))
    }

    @Test func surviveARestartInOrder() throws {
        var memory = DeskMemory(session: "a")
        for index in 0..<3 { memory.record(desk(Double(index), [editor(at: CGFloat(100 + index * 100))])) }
        let read = try #require(DeskMemory.decode(JSONEncoder().encode(memory), session: "b"))
        #expect(read.desks.map(\.id) == ["2", "1", "0"])
        #expect(read.desks.map(\.updated) == memory.desks.map(\.updated))
    }

    @Test func readsNoMoreThanItWouldHaveKept() throws {
        var memory = DeskMemory(session: "a")
        for index in 0..<7 { memory.desks.append(desk(Double(index), [editor(at: CGFloat(100 + index * 60))])) }
        for index in 0..<9 {
            memory.desks.append(SavedDesk(id: "other \(index)", displays: ["display \(index)"], windows: [editor(at: 100)], updated: Date()))
        }
        let read = try #require(DeskMemory.decode(JSONEncoder().encode(memory), session: "a"))
        #expect(read.history(for: DeskMemory.key(for: [main])).map(\.id) == ["0", "1", "2", "3", "4"])
        #expect(Set(read.desks.map(\.displays)).count == DeskMemory.capacity)
    }

    // MARK: Which one

    private func choose(_ history: [SavedDesk], after last: String? = nil, again: Bool = false, now x: CGFloat,
                        away: Set<OpenWindow.Identity> = []) -> DeskChoice? {
        let open = [LayoutFixtures.window("editor", 1, CGRect(x: x, y: 100, width: 600, height: 500))]
        return DeskChoice(history, after: last, again: again) { desk in
            ArrangePlan.desk(desk.windows, windows: open, displays: [main], running: LayoutFixtures.running,
                             starts: LayoutFixtures.starts, away: away)
        }
    }

    private func id(_ choice: DeskChoice?) -> String? {
        switch choice {
        case .restore(let desk, _): "restore \(desk.id)"
        case .inPlace(let desk, _): "in place \(desk.id)"
        case .oldest(let desk, let isInPlace): "oldest \(desk.id)\(isInPlace ? "" : ", not reached")"
        case nil: nil
        }
    }

    @Test func goesToTheNewestThatDiffersThenOneFurtherEachTime() {
        let history = [desk(3, [editor(at: 700)]), desk(2, [editor(at: 400)]), desk(1, [editor(at: 100)])]
        // The mess has settled, so the newest is what is on screen.
        #expect(id(choose(history, now: 700)) == "restore 2")
        #expect(id(choose(history, now: 550)) == "restore 3")
        #expect(id(choose(history, after: "3", now: 700)) == "restore 2")
        #expect(id(choose(history, after: "2", now: 400)) == "restore 1")
        #expect(id(choose(history, after: "1", now: 100)) == "oldest 1")
        // Windows that wouldn't move don't stop it going back.
        #expect(id(choose(history, after: "3", now: 550)) == "restore 2")
        // Remembered for other displays, or already forgotten: start from the newest.
        #expect(id(choose(history, after: "gone", now: 100)) == "restore 3")
        #expect(id(choose([history[0]], now: 700)) == "in place 3")
        #expect(id(choose([], now: 700)) == nil)
    }

    @Test func triesTheSameOneAgainAfterARefusal() {
        let history = [desk(3, [editor(at: 700)]), desk(2, [editor(at: 400)]), desk(1, [editor(at: 100)])]
        #expect(id(choose(history, after: "3", again: true, now: 550)) == "restore 3")
        #expect(id(choose(history, after: "1", again: true, now: 550)) == "restore 1")
        // The window has got there since, so there is nothing to try again.
        #expect(id(choose(history, after: "3", again: true, now: 700)) == "restore 2")
        #expect(id(choose(history, after: "1", again: true, now: 100)) == "oldest 1")
        // Tried twice, and it never got there.
        #expect(id(choose(history, after: "1", now: 550)) == "oldest 1, not reached")
    }

    @Test func isNotAllInPlaceWithoutAWindowThatClosedOrIsAway() {
        let mail = LayoutFixtures.saved("mail", 2, loose, main)
        let history = [desk(2, [editor(at: 400), mail]), desk(1, [editor(at: 100), mail])]
        let elsewhere: Set<OpenWindow.Identity> = [OpenWindow.Identity(pid: 10, windowID: 2)]
        #expect(id(choose(history, after: "1", now: 100)) == "oldest 1, not reached")
        #expect(id(choose(history, after: "1", now: 100, away: elsewhere)) == "oldest 1, not reached")
        #expect(id(choose([desk(1, [editor(at: 100)])], after: "1", now: 100)) == "oldest 1")
    }

    // MARK: When it is from

    @Test func saysTheTimeAndTheDayOnlyWhenItIsNotToday() throws {
        let zone = try #require(TimeZone(identifier: "Australia/Sydney"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute)))
        }
        let now = try date(12, 23, 15, 0)
        func say(_ date: Date, _ locale: String = "en_AU") -> String {
            DeskTime.text(date, now: now, locale: Locale(identifier: locale), timeZone: zone)
        }
        #expect(say(try date(12, 23, 9, 40)) == "9:40 am")
        #expect(say(try date(12, 22, 21, 5)) == "Tue 9:05 pm")
        #expect(say(try date(12, 17, 9, 40)) == "Thu 9:40 am")
        #expect(say(try date(12, 16, 9, 40)) == "16 Dec, 9:40 am")
        #expect(say(try date(12, 23, 9, 40), "en_GB") == "09:40")
    }
}
