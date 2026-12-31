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

    /// Only the splits whose sizes were taken count as used, not every one the apps appear in.
    @Test func namesTheSplitsTheSizesCameFrom() throws {
        var browser = split(["browser", "old-a"], widths: [2100, 1740], updated: 1)
        browser.recordResize(browser.slots[0], usable: usable)
        let unused = split(["browser", "old-b"], widths: [1000, 2840], updated: 2)
        let result = try #require(SplitRestoration.restore(
            windows: [("utility", rect(1920, 1920)), ("browser", rect(0, 1000))], usable: usable, gap: 0, portrait: false,
            display: display, splits: [browser, unused]))
        #expect(result.used == [browser.key])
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

    @Test(arguments: [false, true], [0.0, 8.0])
    func smallLandingErrorsDoNotPreserveAClosedColumn(portrait: Bool, gap: Double) throws {
        let area = portrait ? CGRect(x: 0, y: 0, width: 1050, height: 3840) : CGRect(x: 0, y: 0, width: 3840, height: 1050)
        let extent = (3840 - 3 * gap) / 4
        func tile(_ index: Int, shortBy: Double = 0) -> CGRect {
            let start = Double(index) * (extent + gap)
            return portrait
                ? CGRect(x: 0, y: area.maxY - start - extent + shortBy, width: area.width, height: extent - shortBy)
                : CGRect(x: start, y: 0, width: extent - shortBy, height: area.height)
        }
        let slots = ["first", "closing", "third", "last"].enumerated().map {
            Slot(bundleID: $0.element, rect: UnitRect(tile($0.offset), in: area))
        }
        var saved = LearnedSplit(key: SplitKey(display: display, bundleIDs: slots.map(\.bundleID)),
                                 slots: slots, updated: .now)
        saved.recordResize(slots[0], usable: area)
        for short in [2.0, 4.0, 8.0] {
            for edge in [2, 3] {
                let previous = (0..<4).map { tile($0, shortBy: edge == $0 ? short : 0) }
                let survivors = [0, 2, 3].map { (Optional(slots[$0].bundleID), previous[$0]) }
                let result = try #require(SplitRestoration.frames(windows: survivors, usable: area, gap: gap,
                    portrait: portrait, display: display, splits: [saved], previousFrames: previous))
                #expect(LearnedSplit.coverage(of: result, in: area, gap: gap) >= 0.999)
            }
        }
    }

    @Test func skipsRestorationWhenClosingOutOfATwoDimensionalSplit() throws {
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1130)
        var t3Solo = LearnedSplit(
            key: SplitKey(display: display, bundleIDs: ["t3code"]),
            slots: [Slot(bundleID: "t3code", rect: UnitRect(x: 0, y: 0, width: 1, height: 1))],
            updated: Date(timeIntervalSinceReferenceDate: 1))
        t3Solo.recordResize(t3Solo.slots[0], usable: screen)
        var agySolo = LearnedSplit(
            key: SplitKey(display: display, bundleIDs: ["antigravity"]),
            slots: [Slot(bundleID: "antigravity", rect: UnitRect(x: 0, y: 0, width: 1, height: 1))],
            updated: Date(timeIntervalSinceReferenceDate: 2))
        agySolo.recordResize(agySolo.slots[0], usable: screen)
        let history = [t3Solo, agySolo]

        let topLeft = CGRect(x: 0, y: 565, width: 900, height: 565)
        let bottomLeft = CGRect(x: 0, y: 0, width: 900, height: 565)
        let rightHalf = CGRect(x: 900, y: 0, width: 900, height: 1130)
        let previous = [topLeft, bottomLeft, rightHalf]

        // Closing bottom-left leaves an L-shaped pair: restoration must defer to SplitFill so top-left grows down.
        #expect(SplitRestoration.frames(
            windows: [("t3code", topLeft), ("antigravity", rightHalf)],
            usable: screen, gap: 0, portrait: false, display: display, splits: history, previousFrames: previous) == nil)
        #expect(SplitFill.frames(filling: [bottomLeft], frames: [topLeft, rightHalf], gap: 0, requireAll: true)
            == [CGRect(x: 0, y: 0, width: 900, height: 1130), rightHalf])

        // Closing top-left must likewise defer so bottom-left grows up into the full left half.
        #expect(SplitRestoration.frames(
            windows: [("unisync", bottomLeft), ("antigravity", rightHalf)],
            usable: screen, gap: 0, portrait: false, display: display, splits: history, previousFrames: previous) == nil)
        #expect(SplitFill.frames(filling: [topLeft], frames: [bottomLeft, rightHalf], gap: 0, requireAll: true)
            == [CGRect(x: 0, y: 0, width: 900, height: 1130), rightHalf])

        // Closing the full-height right window must defer so both left-column tiles expand to full width.
        #expect(SplitRestoration.frames(
            windows: [("t3code", topLeft), ("unisync", bottomLeft)],
            usable: screen, gap: 0, portrait: false, display: display, splits: history, previousFrames: previous) == nil)
        #expect(SplitFill.frames(filling: [rightHalf], frames: [topLeft, bottomLeft], gap: 0, requireAll: true)
            == [CGRect(x: 0, y: 565, width: 1800, height: 565), CGRect(x: 0, y: 0, width: 1800, height: 565)])

        // Portrait mirror: two tiles across the top and one full-width tile on the bottom.
        let portraitScreen = CGRect(x: 0, y: 0, width: 1130, height: 1800)
        let pTopLeft = CGRect(x: 0, y: 900, width: 565, height: 900)
        let pTopRight = CGRect(x: 565, y: 900, width: 565, height: 900)
        let pBottom = CGRect(x: 0, y: 0, width: 1130, height: 900)
        #expect(SplitRestoration.frames(
            windows: [("t3code", pTopLeft), ("antigravity", pBottom)],
            usable: portraitScreen, gap: 0, portrait: true, display: display, splits: history,
            previousFrames: [pTopLeft, pTopRight, pBottom]) == nil)
    }

    @Test func usesVerticalAxisWhenBottomHalfClosesOnLandscapeDisplay() throws {
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1130)
        var solo = LearnedSplit(
            key: SplitKey(display: display, bundleIDs: ["t3code"]),
            slots: [Slot(bundleID: "t3code", rect: UnitRect(x: 0, y: 0, width: 1, height: 1))],
            updated: Date(timeIntervalSinceReferenceDate: 1))
        solo.recordResize(solo.slots[0], usable: screen)

        let topHalf = CGRect(x: 0, y: 565, width: 1800, height: 565)
        let bottomHalf = CGRect(x: 0, y: 0, width: 1800, height: 565)
        let recovered = try #require(SplitRestoration.frames(
            windows: [("t3code", topHalf)], usable: screen, gap: 0, portrait: false,
            display: display, splits: [solo], previousFrames: [topHalf, bottomHalf]))
        #expect(recovered == [screen])
    }

    @Test func loneSurvivorIgnoresMultiAppColumnWidths() {
        var threeApp = split(["t3code", "hopper", "antigravity"], widths: [1161, 1739, 940], updated: 1)
        threeApp.recordResize(threeApp.slots[0], usable: usable)
        var twoApp = split(["t3code", "antigravity"], widths: [1168, 2672], updated: 2)
        twoApp.recordResize(twoApp.slots[0], usable: usable)

        let leftHalf = rect(0, 1920)
        let rightHalf = rect(1920, 1920)
        let restored = SplitRestoration.frames(
            windows: [("t3code", leftHalf)], usable: usable, gap: 0, portrait: false,
            display: display, splits: [threeApp, twoApp], previousFrames: [leftHalf, rightHalf])
        #expect(restored == nil)
    }

    @Test func loneSurvivorFromPackedRowExpandsEvenWithGappedSoloSplit() throws {
        var gappedSolo = LearnedSplit(
            key: SplitKey(display: display, bundleIDs: ["t3code"]),
            slots: [Slot(bundleID: "t3code", rect: UnitRect(rect(424, 2550), in: usable))],
            updated: Date(timeIntervalSinceReferenceDate: 3))
        gappedSolo.recordResize(gappedSolo.slots[0], usable: usable)

        let leftHalf = rect(0, 1920)
        let rightHalf = rect(1920, 1920)
        let recovered = try #require(SplitRestoration.frames(
            windows: [("t3code", leftHalf)], usable: usable, gap: 0, portrait: false,
            display: display, splits: [gappedSolo], previousFrames: [leftHalf, rightHalf]))
        #expect(recovered == [usable])
    }

    @Test func unmatchedSlotsDoNotSkewResizeFrequencyPriority() throws {
        var browser = split(["browser", "browser", "other"], widths: [1400, 1200, 1240], updated: 1)
        browser.recordResize(browser.slots[0], usable: usable)
        for _ in 0..<10 { browser.recordResize(browser.slots[1], usable: usable) }

        var workbench = split(["workbench", "other2"], widths: [1800, 2040], updated: 2)
        for _ in 0..<3 { workbench.recordResize(workbench.slots[0], usable: usable) }

        // Only the left browser window survives (matched to slots[0], 1 resize); slots[1]'s 10 resizes are unmatched
        // and must not let browser outrank workbench (3 resizes) for the 960 pt spare width.
        let result = try #require(restore([
            ("browser", rect(0, 960)), ("workbench", rect(1920, 960)), ("utility", rect(2880, 960))
        ], history: [browser, workbench]))

        #expect(result == [rect(0, 1080), rect(1080, 1800), rect(2880, 960)])
    }

    @Test func multiWindowRestorationIgnoresSingleWindowSplitResizeHistory() throws {
        var soloT3 = LearnedSplit(
            key: SplitKey(display: display, bundleIDs: ["t3code"]),
            slots: [Slot(bundleID: "t3code", rect: UnitRect(rect(802, 1758), in: usable))],
            updated: Date(timeIntervalSinceReferenceDate: 10),
            pinned: true)
        for _ in 0..<13 { soloT3.recordResize(soloT3.slots[0], usable: usable) }

        var browserPair = split(["browser", "notes"], widths: [1800, 2040], updated: 5)
        browserPair.recordResize(browserPair.slots[0], usable: usable)

        // Closing a 3rd window leaves [t3code, browser]. The 1-window t3code split with 13 resizes must not
        // participate in multi-window restoration; browser keeps its 1800 pt multi-window width and t3code fills the rest.
        let restored = try #require(SplitRestoration.restore(
            windows: [("t3code", rect(0, 1280)), ("browser", rect(1280, 1280))],
            usable: usable, gap: 0, portrait: false, display: display,
            splits: [soloT3, browserPair],
            previousFrames: [rect(0, 1280), rect(1280, 1280), rect(2560, 1280)]))
        #expect(restored.frames == [rect(0, 2040), rect(2040, 1800)])
        #expect(restored.used == [browserPair.key])

        // With only a 1-window split in history, multi-window restoration returns nil.
        #expect(SplitRestoration.restore(
            windows: [("t3code", rect(0, 1280)), ("browser", rect(1280, 1280))],
            usable: usable, gap: 0, portrait: false, display: display,
            splits: [soloT3],
            previousFrames: [rect(0, 1280), rect(1280, 1280), rect(2560, 1280)]) == nil)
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
