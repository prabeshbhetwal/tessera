import CoreGraphics
import Foundation
import Testing
@testable import TesseraCore

@Suite struct SplitRestorationTests {
    private let usable = CGRect(x: 0, y: 0, width: 3840, height: 1000)
    private let display = "fixture-display"

    @Test func repeatedEvenSplitsDoNotOutvoteAnOlderUnevenPair() throws {
        let exact = split(["browser", "workbench"], widths: [2284, 1556], updated: 1)
        let even = (0..<6).map { index in
            split(["browser", "even-\(index)", "companion-a", "companion-b", "workbench"],
                  widths: [768, 768, 768, 768, 768], updated: Double(index + 2))
        }
        let otherUneven = split(["browser", "outside"], widths: [1100, 2740], updated: 9)
        let history = try JSONDecoder().decode([LearnedSplit].self, from: JSONEncoder().encode([exact, otherUneven] + even))
        #expect(history.allSatisfy { $0.resizePreferences == nil })

        // A foreground utility is nearest the vacancy. The 520 points still go to the browser first.
        let survivors: [(String?, CGRect)] = [
            ("utility", rect(1512, 1024)), ("messages", rect(768, 744)),
            ("workbench", rect(3056, 784)), ("browser", rect(0, 768))
        ]
        let recovered = try #require(restore(survivors, history: history))

        #expect(recovered == [rect(2032, 1024), rect(1288, 744), rect(3056, 784), rect(0, 1288)])
        let afterSecondClose = try #require(restore([
            ("utility", recovered[0]), ("workbench", recovered[2]), ("browser", recovered[3])
        ], history: history))

        #expect(afterSecondClose == [rect(2032, 1024), rect(3056, 784), rect(0, 2032)])
    }

    @Test func directResizeFrequencyWinsWithoutShrinkingOtherWindows() throws {
        var browser = split(["browser", "old-a"], widths: [2100, 1740], updated: 1)
        var workbench = split(["workbench", "old-b"], widths: [1900, 1940], updated: 2)
        for _ in 0..<3 { browser.recordResize(browser.slots[0], usable: usable) }
        workbench.recordResize(workbench.slots[0], usable: usable)

        let result = try #require(restore([
            ("workbench", rect(960, 960)), ("utility", rect(2880, 960)), ("browser", rect(0, 960))
        ], history: [browser, workbench]))

        #expect(result == [rect(1920, 960), rect(2880, 960), rect(0, 1920)])
    }

    @Test func spareWidthPassesToTheNextRememberedAppInOrder() throws {
        var browser = split(["browser", "old-a"], widths: [1400, 2440], updated: 1)
        var workbench = split(["workbench", "old-b"], widths: [1300, 2540], updated: 2)
        var messages = split(["messages", "old-c"], widths: [900, 2940], updated: 3)
        for _ in 0..<5 { browser.recordResize(browser.slots[0], usable: usable) }
        for _ in 0..<3 { workbench.recordResize(workbench.slots[0], usable: usable) }
        messages.recordResize(messages.slots[0], usable: usable)

        let result = try #require(restore([
            ("utility", rect(2500, 500)), ("workbench", rect(900, 600)),
            ("messages", rect(2100, 400)), ("browser", rect(0, 900))
        ], history: [browser, workbench, messages]))

        #expect(result == [rect(3340, 500), rect(1400, 1300), rect(2700, 640), rect(0, 1400)])
    }

    @Test func removingAColumnFillsOnlyPreviouslyPackedRows() throws {
        var saved = split(["browser", "past"], widths: [1100, 2740], updated: 1)
        saved.recordResize(saved.slots[0], usable: usable)
        let row = [rect(0, 960), rect(960, 960), rect(1920, 960), rect(2880, 960)]
        let survivors: [(String?, CGRect)] = [("editor", row[2]), ("browser", row[0]), ("notes", row[3])]
        func recover(from previous: [CGRect]) throws -> [CGRect] {
            try #require(SplitRestoration.frames(windows: survivors, usable: usable, gap: 0, portrait: false,
                                                  display: display, splits: [saved], previousFrames: previous))
        }
        #expect(try recover(from: row) == [rect(1100, 1780), rect(0, 1100), rect(2880, 960)])
        let inset = [row[0], rect(1500, 420), row[2], row[3]]
        #expect(try recover(from: inset) == [row[2], rect(0, 1100), row[3]])
    }

    private func restore(_ windows: [(String?, CGRect)], history: [LearnedSplit]) -> [CGRect]? {
        SplitRestoration.frames(windows: windows, usable: usable, gap: 0, portrait: false, display: display, splits: history)
    }

    private func split(_ apps: [String], widths: [CGFloat], updated: Double) -> LearnedSplit {
        var x: CGFloat = 0
        let slots = zip(apps, widths).map { app, width in
            defer { x += width }
            return Slot(bundleID: app, rect: UnitRect(rect(x, width), in: usable))
        }
        return LearnedSplit(key: SplitKey(display: display, bundleIDs: apps), slots: slots,
                            updated: Date(timeIntervalSinceReferenceDate: updated))
    }

    private func rect(_ x: CGFloat, _ width: CGFloat) -> CGRect {
        CGRect(x: x, y: 0, width: width, height: usable.height)
    }
}
