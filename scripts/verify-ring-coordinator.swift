
@MainActor
final class RingCoordinatorOverlay {
    func prewarm(displays: [DisplayContext]) {}
    func show(origin: CGPoint, displays: [DisplayContext], ring: RingSettings, theme: Theme, reduceMotion: Bool,
              showsRing: Bool = true) {}
    func update(selection: Selection, layers: PreviewLayers?, image: CGImage?, displays: [DisplayContext], pointMode: Bool,
                cancelling: Bool, keyboard: Bool = false, keyboardEnabled: Bool = true, tapToTile: Bool = false,
                hasMoved: Bool = false, reduceMotion: Bool = false) { outline = layers?.fromOutline }
    fileprivate private(set) var outline: CGRect?
    func hide() {}
    func hideHUD() {}
    func showHUD(_ text: String, position: HUDPosition, seconds: Double, appearance: AppearanceMode) {}
}

@MainActor
private final class RingCoordinatorReceipt {
    func prewarm() {}
    func hide() {}
    func show(title: String, action: WindowAction?, settings: TesseraSettings) {}
}

extension Coordinator {
    fileprivate func send(_ event: TriggerOutput) async {
        await handle(event, inputGeneration: inputGeneration, epoch: 0, present: true)
    }

    fileprivate var windowOutline: CGRect? { overlay.outline }
    fileprivate var currentSelection: Selection? { session?.selection }
}

@main
private struct RingCoordinatorFixture {
    static let id = DisplayID(vendor: 1, model: 1, serial: 1, uuid: nil)
    static let bounds = CGRect(x: 0, y: 0, width: 3840, height: 1000)
    static let display = DisplayContext(id: id, visibleFrame: bounds,
                                        range: .init(minCols: 3, maxCols: 6, defaultCols: 5, maxRows: 2, isPortrait: false),
                                        profile: .init(columns: 5))
    static let topology = WindowTopology(primary: 1, displays: [
        .init(number: 1, key: id.storageKey, bounds: bounds, identity: id)
    ])
    static let windowFrame = CGRect(x: 500, y: 100, width: 700, height: 500)
    @MainActor static let window = WindowRef(element: AXUIElementCreateSystemWide(), pid: 1, windowID: 41, bundleID: "fixture.ring")
    static let rows = OSAllocatedUnfairLock(uncheckedState: [row(windowFrame)])
    @MainActor static var placements: [CGRect] = []

    /// The fixture's window at `frame`, as the window server lists it. A floating window isn't on the ordinary layer.
    static func row(_ frame: CGRect) -> [String: Any] {
        [kCGWindowLayer as String: 3, kCGWindowNumber as String: CGWindowID(41), kCGWindowOwnerPID as String: pid_t(1),
         kCGWindowBounds as String: CoordinateSpace.toAX(frame, primaryHeight: bounds.height).dictionaryRepresentation]
    }

    @MainActor static func place(_ frame: CGRect) -> ApplyResult {
        placements.append(frame)
        return .applied(frame)
    }

    @MainActor static func tile() async { preconditionFailure("A column-only apply must never tile") }

    @MainActor static func main() async {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let scenario = CommandLine.arguments[2]
        if scenario == "all" || scenario == "scroll" { await scrollWithDrift(folder: folder) }
        if scenario == "all" || scenario == "outline" { await outlineFollowsTheWindow(folder: folder) }
        if scenario == "all" || scenario == "span" { await clickAfterFlick(folder: folder) }
    }

    @MainActor private static func makeCoordinator(folder: URL) -> Coordinator {
        var settings = TesseraSettings.defaults
        settings.learnSplits = false
        settings.announceSelection = false
        settings.preview.showNeighbours = false
        settings.preview.style = .tint
        settings.ring.tapTilesWindows = true
        settings.ring.scrollChangesColumns = true
        settings.ring.clickToSpan = true
        let store = SettingsStore(fileURL: folder.appendingPathComponent(UUID().uuidString + ".json"))
        return Coordinator(model: SettingsModel(settings: settings), store: store)
    }

    @MainActor private static func scrollWithDrift(folder: URL) async {
        let origin = CGPoint(x: 1920, y: 500)
        for drift in [6.0, 20, 38] {
            let coordinator = makeCoordinator(folder: folder)
            await coordinator.send(.open(origin: origin, at: 10))
            await coordinator.send(.step(1))
            await coordinator.send(.move(CGPoint(x: origin.x + drift, y: origin.y), at: 10.05))
            precondition(coordinator.model.settings.displayOverrides.isEmpty, "A scroll saved before release")
            await coordinator.send(.release(at: 10.10))
            precondition(coordinator.model.settings.displayOverrides[id.storageKey]?.columns == 6,
                         "A \(drift) pt drift discarded the draft on release")
        }
        let cancelled = makeCoordinator(folder: folder)
        await cancelled.send(.open(origin: origin, at: 10))
        await cancelled.send(.step(1))
        await cancelled.send(.move(CGPoint(x: origin.x + 6, y: origin.y), at: 10.05))
        await cancelled.send(.cancel)
        precondition(cancelled.model.settings.displayOverrides.isEmpty, "Cancelling saved a draft")
        precondition(placements.isEmpty, "A column-only release moved a window")
        print("PASS Coordinator saves column drafts despite pointer drift and discards them on cancel")
    }

    /// `learnSplits` is off here, so no snap moves a neighbour and only the window's own outline shows.
    @MainActor private static func outlineFollowsTheWindow(folder: URL) async {
        func soon(_ outline: CGRect?, _ claim: String) async {
            let clock = ContinuousClock(), began = clock.now
            while coordinator.windowOutline != outline, clock.now - began < .seconds(5) { try? await Task.sleep(for: .milliseconds(5)) }
            precondition(coordinator.windowOutline == outline, claim)
        }
        let coordinator = makeCoordinator(folder: folder), origin = CGPoint(x: 1920, y: 500)
        await coordinator.send(.open(origin: origin, at: 10))
        await coordinator.send(.move(CGPoint(x: 1800, y: 500), at: 10.05))
        await soon(windowFrame, "The window about to move isn't outlined")
        rows.withLockUnchecked { $0 = [row(windowFrame.offsetBy(dx: 300, dy: 0))] }
        await soon(nil, "The outline stayed where the window no longer is")
        rows.withLockUnchecked { $0 = [row(windowFrame)] }
        await soon(windowFrame, "The outline didn't come back with the window")
        rows.withLockUnchecked { $0 = [] }
        await soon(nil, "The outline outlived its window")
        await coordinator.send(.cancel)
        precondition(placements.isEmpty, "Looking at an outline moved a window")
        print("PASS Coordinator outlines the window about to move only while it is there")
    }

    @MainActor private static func clickAfterFlick(folder: URL) async {
        let coordinator = makeCoordinator(folder: folder)
        let origin = CGPoint(x: 1920, y: 500)
        let first = CGPoint(x: 60, y: 500)
        let last = CGPoint(x: 3780, y: 500)
        let time = Double(DispatchTime.now().uptimeNanoseconds) / 1e9
        await coordinator.send(.open(origin: origin, at: time))
        await coordinator.send(.move(first, at: time + 0.070))
        precondition(coordinator.currentSelection == .wedge(index: 6, action: .leftHalf))
        await coordinator.send(.anchor(first))
        let span = ColumnSpan(columns: 0...4, band: .full)
        for (index, x) in [500.0, 1000, 1500, 1920, 2400, 2900, 3400, last.x].enumerated() {
            await coordinator.send(.move(CGPoint(x: x, y: last.y), at: time + 0.10 + Double(index) * 0.008))
        }
        await coordinator.send(.release(at: time + 0.17))
        try? await Task.sleep(for: .milliseconds(50))
        precondition(placements == [GridGeometry.frame(for: span, display: display)],
                     "Clicking after a fast move did not place a window across columns 1–5")
        print("PASS Coordinator anchors immediately after a fast move and applies the entire span")
    }
}
