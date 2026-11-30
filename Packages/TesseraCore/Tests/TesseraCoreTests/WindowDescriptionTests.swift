import CoreGraphics
import Testing
@testable import TesseraCore

@Suite struct WindowDescriptionTests {
    @Test func framesUseWholePointsIncludingNegativeOrigins() {
        let frame = CGRect(x: -25.75, y: 4.5, width: 900.25, height: 650.5)
        #expect(WindowInfo(app: nil, bundleID: nil, frame: frame, displayIndex: nil).frameDescription == "900×650 at -25, 4")
    }

    @Test func unrepresentableFramesHaveNoDescription() {
        let frames: [CGRect] = [
            .null, .zero, CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1),
            CGRect(x: 0, y: CGFloat.infinity, width: 1, height: 1),
            CGRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude, height: 1),
            CGRect(x: 1, y: 1, width: -2, height: 1)
        ]
        for frame in frames {
            #expect(WindowInfo(app: nil, bundleID: nil, frame: frame, displayIndex: nil).frameDescription == nil)
        }
    }
}
