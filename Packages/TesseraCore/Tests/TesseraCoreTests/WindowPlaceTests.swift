import CoreGraphics
import Testing
import TesseraCore

@Suite struct WindowPlaceTests {
    private let main = LayoutFixtures.main

    @Test func comesBackExactlyOnTheSameDisplay() {
        let frame = CGRect(x: 123, y: 77, width: 640, height: 480)
        #expect(WindowPlace.matches(LayoutFixtures.place("editor", frame, main).frame(on: main), frame))
    }

    @Test(arguments: [WindowAction.leftHalf, .rightHalf, .topRightQuarter, .maximize])
    func followsResolutionDockAndGap(_ action: WindowAction) {
        let place = LayoutFixtures.place("editor", LayoutFixtures.half(action, main), main)
        let changed = LayoutFixtures.display(1, CGRect(x: -500, y: 40, width: 2560, height: 1440), gap: 20, padding: 4, dock: 90)
        #expect(WindowPlace.matches(place.frame(on: changed), LayoutFixtures.half(action, changed)))
    }

    @Test func neighboursKeepExactlyOneGapAfterItChanges() {
        let left = LayoutFixtures.place("editor", LayoutFixtures.half(.leftHalf, main), main)
        let right = LayoutFixtures.place("browser", LayoutFixtures.half(.rightHalf, main), main)
        let wide = LayoutFixtures.display(1, main.frame, gap: 30)
        let between = right.frame(on: wide).minX - left.frame(on: wide).maxX
        #expect(abs(between - 30) < 0.5)
    }

    @Test func aWindowPartlyOffTheEdgeStaysThereButAnUnreachableOneComesBack() {
        let hanging = CGRect(x: 1300, y: 200, width: 600, height: 500)
        #expect(WindowPlace.matches(LayoutFixtures.place("editor", hanging, main).frame(on: main), hanging))
        let lost = WindowPlace(bundleID: "editor", display: main.id.storageKey,
                               rect: UnitRect(x: 0.2, y: 1.5, width: 0.4, height: 0.4))
        #expect(main.visibleFrame.contains(lost.frame(on: main)))
    }

    @Test func refusesADisplayThatCannotBeFoundAgain() {
        let twin = DisplayID(vendor: 1, model: 2, serial: 0, uuid: nil, disambiguator: "display:7")
        let display = DisplayContext(id: twin, visibleFrame: main.frame, range: main.range, profile: main.profile)
        let frame = CGRect(x: 10, y: 10, width: 300, height: 300)
        #expect(WindowPlace(bundleID: "editor", frame: frame, on: display) == nil)
        #expect(WindowPlace(bundleID: "", frame: frame, on: main) == nil)
    }
}
