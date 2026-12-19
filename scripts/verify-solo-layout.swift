import AppKit
import TesseraCore

/// Drives the production AX callbacks, debounce, fill and join against synthetic window frames only.
@MainActor enum VerifySoloLayout {
    enum Failure: Error { case wrongFrame, missedLearning, unexpectedLearning, undo, staleMove, splitChanged }
    static let screen = CGRect(x: 0, y: 0, width: 3840, height: 1050)
    static let half = CGRect(x: 0, y: 0, width: 1920, height: 1050)
    static let third = CGRect(x: 1280, y: 0, width: 1280, height: 1050)
    static let custom = CGRect(x: 1320, y: 40, width: 1200, height: 930)
    static let app = "fixture.editor"

    static func pair() -> ClosePriorityFixture {
        ClosePriorityFixture([(app, half), ("fixture.peer", half.offsetBy(dx: 1920, dy: 0))],
                             frontToBack: [0, 1], usable: screen)
    }

    static func run() async throws {
        try await learnAndRestore()
        try await close(mode: .third, saved: nil, minimise: false, expected: third)
        try await close(mode: .keep, saved: nil, minimise: false, expected: half)
        try await close(mode: .third, saved: custom, minimise: true, expected: custom)
        try await close(mode: .third, saved: custom, minimise: true, expected: half, leaveSpace: true)
        try await constrainedWindow()
        try await staleAndUnattended()
        print("PASS: Solo defaults, saved app priority, keep, minimise reservations, manual learning and Undo")
    }

    private final class Mouse { var down = false }

    private static func learnAndRestore() async throws {
        let fixture = pair()
        let (owner, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: screen)
        defer { owner.stop() }
        let mouse = Mouse()
        owner.soloMouseDown = { mouse.down }
        let key = display.id.storageKey
        var layout = SoloLayout()
        layout.learn = true
        layout.restoreOnOpen = true
        model.settings.setSoloLayout(layout, on: display)
        model.onChange = { [weak owner] next in owner?.configurationChanged(next) }
        owner.configurationChanged(model.settings)
        let first = fixture.windows[0]
        owner.watch(fixture.visible(), display: display)
        fixture.remove(1)
        owner.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[1].element)
        for _ in 0..<100 {
            if owner.pendingFills[key] == nil, owner.soloObservers[key]?.watched == [first] { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        guard fixture.visible().first?.frame == screen, let solo = owner.soloObservers[key],
              owner.watchers[key]?.watched.isEmpty != false,
              model.settings.soloLayouts?[key]?.apps.isEmpty == true else { throw Failure.wrongFrame }
        mouse.down = true
        _ = fixture.write(CoordinateSpace.toAX(custom, primaryHeight: screen.height), first, false)
        solo.handle(kAXResizedNotification, element: first.element)
        solo.handle(kAXMovedNotification, element: first.element)
        mouse.down = false
        for _ in 0..<60 {
            if model.settings.soloLayouts?[key]?.apps[app] != nil { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        guard let saved = model.settings.soloLayouts?[key]?.apps[app],
              WindowService.matches(saved.absolute(in: screen), custom) else { throw Failure.missedLearning }
        guard model.settings.learnedSplits.isEmpty else { throw Failure.splitChanged }
        print("PASS: Closing to one window keeps a separate hand-resize observer without learning the automatic fill")
        // A new process for the same app opens alone. The join must honour the learned frame.
        let next = pair()
        next.remove(1)
        let (newOwner, newModel, newDisplay) = VerifySplitReopen.makeWatchers(fixture: next, usable: screen)
        defer { newOwner.stop() }
        newOwner.soloMouseDown = { false }
        newModel.settings = model.settings
        let ticket = newOwner.windows.mutationContext.capture()
        let request = SplitWatchers.JoinRequest(pid: next.windows[0].pid, trigger: "launch", origin: ticket,
                                                 known: [:], groups: [:], startsGroups: true, restored: false,
                                                 existing: [], restoringMinimised: false, freshApp: true)
        let outcome = await newOwner.join(request)
        guard outcome.0 == .tiled, let landed = next.visible().first?.frame,
              WindowService.matches(landed, custom), let move = newOwner.lastSoloMove,
              move.display == newDisplay.id.storageKey else { throw Failure.wrongFrame }
        let undo = await newOwner.windows.undoLast(expectedMarker: move.marker)
        guard undo.restored, next.visible().first?.frame == half else { throw Failure.undo }
        print("PASS: Fresh single-window launch restores the saved frame and records a reversible move")
    }

    private static func close(mode: SoloMode, saved: CGRect?, minimise: Bool, expected: CGRect,
                              leaveSpace: Bool = false) async throws {
        let fixture = pair()
        let (owner, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: screen)
        defer { owner.stop() }
        var layout = SoloLayout()
        layout.mode = mode
        if let saved { layout.remember(saved, for: app, usable: screen) }
        model.settings.setSoloLayout(layout, on: display)
        if leaveSpace { model.settings.splitOnMinimise = .leaveSpace }
        owner.watch(fixture.visible(), display: display)
        let key = display.id.storageKey
        fixture.remove(1, minimised: minimise)
        owner.watchers[key]?.handle(minimise ? kAXWindowMiniaturizedNotification : kAXUIElementDestroyedNotification,
                                    element: fixture.windows[1].element)
        for _ in 0..<100 where owner.pendingFills[key] != nil { try await Task.sleep(for: .milliseconds(40)) }
        guard let landed = fixture.visible().first?.frame, WindowService.matches(landed, expected),
              model.settings.soloLayouts?[key] == layout else { throw Failure.wrongFrame }
        if expected != half {
            guard let receipt = owner.lastSoloMove, await owner.windows.undoLast(expectedMarker: receipt.marker).restored,
                  fixture.visible().first?.frame == half else { throw Failure.undo }
        } else if owner.lastSoloMove != nil { throw Failure.undo }
    }

    private static func constrainedWindow() async throws {
        let fixture = pair()
        fixture.state.withLock { $0.maximumWidth = 3800 }
        let (owner, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: screen)
        defer { owner.stop() }
        var layout = SoloLayout()
        layout.learn = true
        model.settings.setSoloLayout(layout, on: display)
        let key = display.id.storageKey
        owner.watch(fixture.visible(), display: display)
        fixture.remove(1)
        owner.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[1].element)
        for _ in 0..<100 where owner.pendingFills[key] != nil { try await Task.sleep(for: .milliseconds(40)) }
        guard owner.pendingFills[key] == nil,
              owner.workspaceStore[owner.workspaceKey(key)]?.recoveryPending == false,
              owner.soloObservers[key]?.watched == [fixture.windows[0]],
              let move = owner.lastSoloMove, move.frame.width == 3800,
              await owner.windows.undoLast(expectedMarker: move.marker).restored,
              fixture.visible().first?.frame == half else { throw Failure.undo }
        print("PASS: A constrained solo landing retains learning and Undo without retrying the old split")
    }

    private static func staleAndUnattended() async throws {
        let fixture = pair()
        fixture.remove(1)
        let (owner, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: screen)
        defer { owner.stop() }
        let key = display.id.storageKey
        let mouse = Mouse()
        owner.soloMouseDown = { mouse.down }
        var layout = SoloLayout()
        layout.learn = true
        layout.restoreOnOpen = true
        model.settings.setSoloLayout(layout, on: display)
        await owner.arm(fixture.visible(), on: display)
        guard let observer = owner.soloObservers[key] else { throw Failure.missedLearning }
        let window = fixture.windows[0]
        _ = fixture.write(third, window, false)
        observer.handle(kAXMovedNotification, element: window.element)
        guard !observer.adjusting else { throw Failure.unexpectedLearning }
        let stale = owner.windows.mutationContext.capture()
        mouse.down = true
        observer.handle(kAXMovedNotification, element: window.element)
        mouse.down = false
        guard !(await owner.restoreSolo(window, on: display, ticket: stale)) else { throw Failure.staleMove }
        owner.windows.mutationContext.supersedeLayouts(on: [key])
        try await Task.sleep(for: .milliseconds(1200))
        guard model.settings.soloLayouts?[key]?.apps.isEmpty == true else { throw Failure.unexpectedLearning }
        print("PASS: App-driven moves, stale layout tickets and interrupted drags cannot teach or reapply solo placement")
    }
}
