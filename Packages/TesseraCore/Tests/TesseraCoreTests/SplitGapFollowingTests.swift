import CoreGraphics
import Foundation
import Testing
@testable import TesseraCore

@Suite struct SplitGapFollowingTests {
    private let usable = CGRect(x: 100, y: 50, width: 2000, height: 1000)

    private func split(_ frames: [CGRect], gap: Double?) -> LearnedSplit {
        LearnedSplit(key: SplitKey(display: "d", bundleIDs: frames.indices.map { "\($0)" }),
                     slots: frames.enumerated().map { Slot(bundleID: "\($0)", rect: UnitRect($1, in: usable)) },
                     updated: Date(timeIntervalSince1970: 0), gap: gap)
    }

    private func frames(_ split: LearnedSplit) -> [CGRect] {
        split.slots.map { slot in
            let r = slot.rect.absolute(in: usable)
            return CGRect(x: r.minX.rounded(), y: r.minY.rounded(), width: r.width.rounded(), height: r.height.rounded())
        }
    }

    @Test func dividersStayPutWhileTheirSpaceFollowsTheGap() {
        let row = [CGRect(x: 100, y: 50, width: 595, height: 1000), CGRect(x: 705, y: 50, width: 1395, height: 1000)]
        let wider = split(row, gap: 10).following(gap: 30, usable: usable)
        #expect(frames(wider) == [CGRect(x: 100, y: 50, width: 585, height: 1000), CGRect(x: 715, y: 50, width: 1385, height: 1000)])
        #expect(frames(wider.following(gap: 10, usable: usable)) == row)
        #expect(frames(split(row, gap: 10).following(gap: 0, usable: usable)).map(\.width) == [600, 1400])
    }

    /// A tall window beside two stacked ones: the column divider moves once for the tall window.
    @Test func everyDividerOfAGroupFollows() {
        let group = [CGRect(x: 100, y: 50, width: 1000, height: 1000),
                     CGRect(x: 1100, y: 550, width: 1000, height: 500), CGRect(x: 1100, y: 50, width: 1000, height: 500)]
        #expect(frames(split(group, gap: 0).following(gap: 20, usable: usable)) == [
            CGRect(x: 100, y: 50, width: 990, height: 1000),
            CGRect(x: 1110, y: 560, width: 990, height: 490), CGRect(x: 1110, y: 50, width: 990, height: 490)])
    }

    @Test func aSpaceLeftOnPurposeStays() {
        let row = [CGRect(x: 100, y: 50, width: 500, height: 1000), CGRect(x: 900, y: 50, width: 1200, height: 1000)]
        #expect(frames(split(row, gap: 10).following(gap: 30, usable: usable)) == row)
    }

    @Test func aSplitThatCannotFollowIsUnchanged() {
        let row = [CGRect(x: 100, y: 50, width: 10, height: 1000), CGRect(x: 110, y: 50, width: 1990, height: 1000)]
        for (made, gap) in [(nil, 20), (-1, 20), (.infinity, 20), (0, .nan), (0, 0), (0, 40)] as [(Double?, Double)] {
            let original = split(row, gap: made)
            let result = original.following(gap: gap, usable: usable)
            #expect(result.slots == original.slots)
        }
    }
}
