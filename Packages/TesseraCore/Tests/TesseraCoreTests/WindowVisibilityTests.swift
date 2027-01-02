import CoreGraphics
import Testing
@testable import TesseraCore

@Suite struct WindowVisibilityTests {
    @Test func fragmentLimitCannotExposeAWindowBehindAFullCover() {
        let frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let stripes = (1...20).flatMap { i in
            [CGRect(x: i * 40, y: 0, width: 10, height: 1000), CGRect(x: 0, y: i * 40, width: 1000, height: 10)]
        }
        let all = stripes + [frame, frame]
        #expect(WindowVisibility.exposedIndices(all).contains(stripes.count))
        #expect(!WindowVisibility.exposedIndices(all).contains(all.count - 1))
    }

    @Test func twoForegroundWindowsHideTheWindowBehindThem() {
        let frames = [CGRect(x: 0,y: 0,width: 500,height: 800), CGRect(x: 500,y: 0,width: 500,height: 800), CGRect(x: 0,y: 0,width: 1000,height: 800)]
        #expect(WindowVisibility.exposedIndices(frames) == [0,1])
    }
    @Test func partiallyExposedWindowsRemainEligible() {
        #expect(WindowVisibility.exposedIndices([CGRect(x: 0,y: 0,width: 600,height: 800),CGRect(x: 500,y: 0,width: 500,height: 800)]) == [0,1])
    }
    // A fixed-size alert in front covers the window behind it but is never picked (the join -> fill loop it caused).
    @Test func fixedSizeWindowOccludesButIsNeverSelected() {
        let alert = CGRect(x: 0, y: 0, width: 420, height: 140), under = CGRect(x: 0, y: 0, width: 400, height: 120)
        let side = CGRect(x: 500, y: 0, width: 500, height: 800)
        #expect(WindowVisibility.selectedIndices([alert, under, side], resizable: [false, true, true],
                                                 forced: [false, false, false]) == [2])
    }
    @Test func forcedWindowIsKeptWhenCoveredButNotWhenFixed() {
        let front = CGRect(x: 0, y: 0, width: 1000, height: 800), behind = CGRect(x: 100, y: 100, width: 300, height: 300)
        #expect(WindowVisibility.selectedIndices([front, behind], resizable: [true, true], forced: [false, true]) == [0, 1])
        #expect(WindowVisibility.selectedIndices([front, behind], resizable: [true, false], forced: [false, true]) == [0])
    }

    @Test func explicitTilingCanKeepCoveredResizableWindows() {
        let left = CGRect(x: 0, y: 0, width: 500, height: 800)
        let right = CGRect(x: 500, y: 0, width: 500, height: 800)
        let behindBoth = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let fixed = CGRect(x: 200, y: 200, width: 400, height: 400)
        let frames = [left, right, behindBoth, fixed]
        let resizable = [true, true, true, false]
        let forced = [false, false, false, true]

        #expect(WindowVisibility.selectedIndices(frames, resizable: resizable, forced: forced, includeCovered: true) == [0, 1, 2])
        #expect(WindowVisibility.selectedIndices(frames, resizable: resizable, forced: forced, includeCovered: false) == [0, 1])
        #expect(WindowVisibility.selectedIndices(frames, resizable: resizable, forced: forced) == [0, 1])
    }

    @Test func gapBetweenForegroundWindowsRemainsVisible() {
        #expect(WindowVisibility.exposedIndices([CGRect(x: 0,y: 0,width: 400,height: 800),CGRect(x: 600,y: 0,width: 400,height: 800),CGRect(x: 0,y: 0,width: 1000,height: 800)]) == [0,1,2])
    }

    @Test func subPointSliversAreIgnoredAndDisjointCoversSkipCleanly() {
        // 1 pt gap between two foreground windows does not expose the window behind them.
        let onePointGap = [
            CGRect(x: 0, y: 0, width: 500, height: 800),
            CGRect(x: 501, y: 0, width: 499, height: 800),
            CGRect(x: 0, y: 0, width: 1000, height: 800),
        ]
        #expect(WindowVisibility.exposedIndices(onePointGap) == [0, 1])

        // 2 pt gap exposes the background window.
        let twoPointGap = [
            CGRect(x: 0, y: 0, width: 500, height: 800),
            CGRect(x: 502, y: 0, width: 498, height: 800),
            CGRect(x: 0, y: 0, width: 1000, height: 800),
        ]
        #expect(WindowVisibility.exposedIndices(twoPointGap) == [0, 1, 2])

        // Disjoint foreground windows do not hide a window on another part of the desktop,
        // while four quadrants jointly covering a window still hide it completely.
        let disjoint = (0..<20).map { i in CGRect(x: CGFloat(i * 100), y: 2000, width: 80, height: 80) }
        let quadrants = [
            CGRect(x: 0, y: 0, width: 500, height: 400),
            CGRect(x: 500, y: 0, width: 500, height: 400),
            CGRect(x: 0, y: 400, width: 500, height: 400),
            CGRect(x: 500, y: 400, width: 500, height: 400),
        ]
        let hidden = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let exposedSide = CGRect(x: 1200, y: 0, width: 400, height: 800)
        let all = disjoint + quadrants + [hidden, exposedSide]
        let indices = WindowVisibility.exposedIndices(all)
        #expect(!indices.contains(disjoint.count + quadrants.count))
        #expect(indices.contains(disjoint.count + quadrants.count + 1))
    }
}
