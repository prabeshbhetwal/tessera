import CoreGraphics
import Testing
@testable import TesseraCore

@Suite struct VacancyCoverageTests {
    private func display(portrait: Bool, gap: Double, minimum: Double = 500) -> DisplayContext {
        let usable = CGRect(x: -1200, y: 100, width: portrait ? 1080 : 3840, height: portrait ? 3840 : 1080)
        var layout = GroupLayoutSettings(preference: .sideBySide, minimumTileWidth: minimum, minimumTileHeight: minimum)
        layout.maximumRows = 4
        return DisplayContext(
            id: DisplayID(vendor: 1, model: 2, serial: 3, uuid: nil), visibleFrame: usable,
            range: ColumnRange(minCols: 2, maxCols: 6, defaultCols: 4, maxRows: 4, isPortrait: portrait),
            profile: DisplayProfile(columns: 4, gap: gap, padding: 0, groupLayout: layout))
    }

    @Test(arguments: [false, true], [0.0, 8.0, 17.0])
    func everyDepartureFromAPackedLine(portrait: Bool, gap: Double) throws {
        let display = display(portrait: portrait, gap: gap)
        for count in 2...8 {
            let row = GridGeometry.tiles(count, display: display)
            for mask in 1..<((1 << count) - 1) {
                let closed = row.indices.filter { mask & (1 << $0) != 0 }.map { row[$0] }
                let survivors = row.indices.filter { mask & (1 << $0) == 0 }.map { row[$0] }
                let result = try #require(SplitFill.frames(filling: closed, frames: survivors, gap: gap, requireAll: true),
                                          "count \(count), departed mask \(mask)")
                #expect(result.count == survivors.count && !SplitReflow.stacked(result))
                #expect(LearnedSplit.coverage(of: result, in: display.visibleFrame, gap: gap) > 0.9999)
                #expect(zip(result, survivors).allSatisfy { $0.insetBy(dx: -0.01, dy: -0.01).contains($1) })
            }
        }
    }

    @Test(arguments: [false, true])
    func sharingAroundAReservationLeavesItsFrameAlone(portrait: Bool) throws {
        let display = display(portrait: portrait, gap: 8)
        let row = GridGeometry.tiles(3, display: display)
        let group = [row[0], row[2], row[2]]
        let shared = try #require(GroupTiling.sharingTiles(group, newcomers: [2], reserved: [row[1]], on: display))
        let plan = try #require(GroupTiling.sharingPlan(group, newcomers: [2], reserved: [row[1]], on: display))
        #expect(Set(plan.members) == [1, 2])
        #expect(plan.frames == shared)
        #expect(shared[0] == row[0])
        #expect(GroupTiling.preservesMinimumTileSize(shared, on: display))
        #expect(GroupTiling.acceptsLearnedFrames(shared + [row[1]], on: display))
        #expect(LearnedSplit.coverage(of: shared + [row[1]], in: display.visibleFrame, gap: 8) > 0.9999)
        #expect(!shared.contains { $0.intersects(row[1]) })
        let tooSmall = self.display(portrait: portrait, gap: 8, minimum: 720)
        #expect(GroupTiling.sharingTiles(group, newcomers: [2], reserved: [row[1]], on: tooSmall) == nil)
    }

    @Test func shareTheRightColumnWhenNoNewColumnFits() throws {
        let usable = CGRect(x: 0, y: 0, width: 1600, height: 1250)
        let display = DisplayContext(
            id: DisplayID(vendor: 1, model: 2, serial: 3, uuid: nil), visibleFrame: usable,
            range: ColumnRange(minCols: 2, maxCols: 3, defaultCols: 2, maxRows: 3, isPortrait: false),
            profile: DisplayProfile(columns: 2, gap: 0, padding: 0))
        let reserved = CGRect(x: 0, y: 0, width: 800, height: 1250)
        let right = CGRect(x: 800, y: 0, width: 800, height: 625)
        let group = [right, right.offsetBy(dx: 0, dy: 625), right]
        let shared = try #require(GroupTiling.sharingTiles(group, newcomers: [2], reserved: [reserved], on: display))
        #expect(shared.allSatisfy { $0.minX == 800 && $0.width == 800 && $0.height >= 400 })
        #expect(LearnedSplit.coverage(of: shared + [reserved], in: usable, gap: 0) > 0.9999)
        #expect(GroupTiling.sharingTiles(group, newcomers: [2], reserved: [reserved],
                                         on: display, allowPerpendicular: false) == nil)
        #expect(!GroupTiling.keepsClear([right.offsetBy(dx: -1, dy: 0)], of: [reserved]))
    }
}
