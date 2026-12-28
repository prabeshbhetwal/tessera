import AppKit
import TesseraCore

/// Dragging a divider further than a neighbour can shrink brings the dragged edge back, so nothing is left overlapping.
@MainActor
enum VerifyDragLimits {
    private static let size = ClosePriorityFixture.usable.size

    static func run() async throws {
        let checks = CheckList()
        let halves = [rect(0, 1920), rect(1920, 1920)]
        await verify("A divider dragged past 120 pt comes back", halves, dragged: 3800,
                     expected: [rect(0, 3720), rect(3720, 120)], checks)
        await verify("A divider dragged past an app's own minimum comes back", halves, minimumWidths: [1: 744], dragged: 3400,
                     expected: [rect(0, 3096), rect(3096, 744)], checks)
        await verify("A middle window that can't shrink pushes the one after it", [rect(0, 1200), rect(1200, 1440), rect(2640, 1200)],
                     minimumWidths: [1: 744], dragged: 2200, expected: [rect(0, 2200), rect(2200, 744), rect(2944, 896)], checks)
        await verify("A divider beside a stack comes back when one of the stack can't shrink",
                     [rect(0, 1920), CGRect(x: 1920, y: 500, width: 1920, height: 500), CGRect(x: 1920, y: 0, width: 1920, height: 500)],
                     minimumWidths: [1: 744], dragged: 3400,
                     expected: [rect(0, 3096), CGRect(x: 3096, y: 500, width: 744, height: 500), CGRect(x: 3096, y: 0, width: 744, height: 500)],
                     checks)
        // Unchanged: a neighbour that can't grow leaves the space, and the edge stays where it was dragged.
        await verify("A divider dragged away from a window that can't grow stays put", halves, maximumWidth: 1920, dragged: 1000,
                     expected: [rect(0, 1000), rect(1920, 1920)], checks)
        try checks.finish()
    }

    private static func verify(_ claim: String, _ frames: [CGRect], minimumWidths: [Int: CGFloat] = [:], maximumWidth: CGFloat = .infinity,
                               dragged edge: CGFloat, expected: [CGRect], _ checks: CheckList) async {
        let fixture = ClosePriorityFixture(frames.enumerated().map { ("fixture.\($0)", $1) },
                                           frontToBack: Array(frames.indices), minimumWidths: minimumWidths)
        fixture.state.withLock { $0.maximumWidth = maximumWidth }
        let (owner, model, display) = VerifyClosePriority.setup(fixture)
        defer { owner.stop() }
        var pressed = true
        let watcher = SplitWatcher(windows: owner.windows, displays: owner.displays, model: model, mouseButtonsPressed: { pressed })
        defer { watcher.stop() }
        let group = fixture.visible(retaining: fixture.windows)
        watcher.watch(group, display: display)
        var undoMarker: Int?
        watcher.onHelpEvent = { if let marker = $0.undoMarker { undoMarker = marker } }
        let hand = fixture.windows[0]
        fixture.state.withLock { $0.frames[hand.windowID!]?.size.width = edge }
        watcher.handle(kAXResizedNotification, element: hand.element)
        pressed = false
        await eventually { !watcher.isBusy && watcher.handWindow == nil && undoMarker != nil }
        let landed = fixture.windows.map { CoordinateSpace.fromAX(fixture.read($0)!, primaryHeight: size.height) }
        let fits = zip(landed, expected).allSatisfy { WindowService.matches($0, $1) }
        if !fits { print("landed \(landed)") }
        checks.expect(fits, claim)
    }

    private static func rect(_ x: CGFloat, _ width: CGFloat) -> CGRect { VerifyClosePriority.rect(x, width) }
}
