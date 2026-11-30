import AppKit
import TesseraCore

@MainActor enum VerifyPendingSplitLifecycle {
    @MainActor private struct Fixture {
        let frames: WorkspaceFixture
        let model: SettingsModel
        let context: WindowMutationContext
        let windows: WindowService
        let displays: DisplayService
        let watchers: SplitWatchers

        init(frames: WorkspaceFixture, replacing replacement: WindowRef? = nil) {
            self.frames = frames
            let model = SettingsModel()
            model.settings.snapSeconds = 0
            model.settings.splitOnMinimise = .leaveSpace
            model.settings.splitOnCloseKeepsRunning = .retile
            self.model = model
            context = WindowMutationContext(topology: frames.topology, workspaces: frames.spaces)
            windows = WindowService(readFrame: frames.read, writeFrame: frames.write,
                visibleWindows: { frame, _, _, _ in
                    let found = frames.visible(frame)
                    guard let replacement else { return found }
                    return found.map { ($0.window.windowID == replacement.windowID ? replacement : $0.window, $0.frame) }
                },
                removalKind: { ref in frames.state.withLock { $0.removed[ref.windowID!] } }, mutationContext: context)
            displays = DisplayService(settings: { model.settings }, snapshotProvider: frames.displays)
            watchers = SplitWatchers(windows: windows, displays: displays, model: model)
        }
    }

    static func run() async throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let fixture = Fixture(frames: WorkspaceFixture(elementPID: pid))
        try await verifyPendingReflow(fixture)
        try verifyForgetScope(fixture)
        try await verifyMinimisedClose(fixture)
        try await verifyReopenedSlot(WorkspaceFixture(elementPID: pid))
        try await verifyHandResize(Fixture(frames: WorkspaceFixture(elementPID: pid)))
    }

    private static func verifyPendingReflow(_ fixture: Fixture) async throws {
        let first = fixture.displays.displays[0]
        let key = first.id.storageKey
        fixture.watchers.watch(fixture.frames.visible(first.frame), display: first)
        defer { fixture.watchers.stop() }
        let stale = fixture.context.capture(), follower = fixture.frames.refs[1]
        let oldFrame = fixture.frames.read(follower)
        fixture.model.settings.splitReflowsNeighbours = false
        fixture.watchers.configurationChanged(fixture.model.settings)
        guard !fixture.context.isCurrent(stale, on: [key]) else { throw Failure.reflowStillCurrent }

        // The frames were computed before the switch, but the WindowService actor has not executed them yet.
        let result = await WindowMutationScope.$ticket.withValue(stale) {
            await fixture.windows.moveTogether(
                [(follower, CGRect(x: 710, y: 0, width: 290, height: 800))],
                primaryHeight: 800, duration: 0)
        }
        guard result.landed.count == 1, result.landed[0] == nil, fixture.frames.read(follower) == oldFrame,
              fixture.frames.state.withLock({ $0.writes.isEmpty }) else { throw Failure.reflowWroteAfterDisable }
        print("PASS: Disabling neighbour reflow prevents an already planned write from landing")
    }

    private static func verifyForgetScope(_ fixture: Fixture) throws {
        let a = fixture.displays.displays[0], b = fixture.displays.displays[1]
        let members = fixture.frames.visible(a.frame)
        let splitKey = SplitKey(members, on: a)
        let slots = members.map {
            Slot(bundleID: $0.window.bundleID!, rect: UnitRect($0.frame, in: a.visibleFrame))
        }
        fixture.model.settings.learnedSplits = [.init(key: splitKey, slots: slots, updated: Date())]
        fixture.watchers.configurationChanged(fixture.model.settings)
        fixture.watchers.watch(members, display: a)
        fixture.watchers.watch(fixture.frames.visible(b.frame), display: b)
        defer { fixture.watchers.stop() }
        let first = fixture.watchers.workspaceKey(a.id.storageKey), second = fixture.watchers.workspaceKey(b.id.storageKey)
        let before = fixture.context.capture()
        let secondaryRevision = fixture.watchers.watchers[second.display]?.revision
        fixture.watchers.resumeWorkspace(second)
        let secondaryResume = fixture.watchers.resumeIDs[second.display]

        fixture.watchers.cancelLearning(on: first.display)
        fixture.model.settings.learnedSplits = SplitMemory.forget(splitKey, in: fixture.model.settings.learnedSplits)
        fixture.watchers.configurationChanged(fixture.model.settings)
        guard !fixture.context.isCurrent(before, on: [first.display]),
              fixture.context.isCurrent(before, on: [second.display]),
              fixture.watchers.workspaceStore[second] != nil,
              fixture.watchers.watchers[second.display]?.revision == secondaryRevision,
              secondaryResume != nil, fixture.watchers.resumeIDs[second.display] == secondaryResume else {
            throw Failure.forgetCancelledOtherDisplay
        }
        print("PASS: Forget Split preserves the other display's watch, workspace record and queued recovery")
    }

    private static func verifyMinimisedClose(_ fixture: Fixture) async throws {
        let display = fixture.displays.displays[0]
        let origin = fixture.watchers.workspaceKey(display.id.storageKey)
        let minimised = fixture.frames.refs[0], survivor = fixture.frames.refs[1]
        fixture.watchers.watch(fixture.frames.visible(display.frame), display: display)
        defer { fixture.watchers.stop() }
        await fixture.watchers.reserveMembers([minimised], on: origin.display, minimised: true)
        fixture.frames.state.withLock { state in
            state.visible[origin.display]?[11] = [survivor.windowID!]
            state.removed[minimised.windowID!] = true // The AX read still says minimised after the destruction notification.
        }
        guard fixture.watchers.workspaceStore[origin]?.reserved.map(\.window) == [minimised] else {
            throw Failure.reservationMissing
        }
        fixture.watchers.minimisedWindows.onClosed?(minimised)
        let full = CGRect(x: 0, y: 0, width: 1000, height: 800)
        for _ in 0..<100 {
            if fixture.frames.read(survivor) == full,
               fixture.watchers.workspaceStore[origin]?.reserved.isEmpty == true,
               fixture.watchers.workspaceStore[origin]?.restores.isEmpty == true {
                print("PASS: A minimised window's destruction releases its gap even when its app remains open")
                return
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw Failure.destroyedWindowStillReserved
    }

    private static func verifyReopenedSlot(_ frames: WorkspaceFixture) async throws {
        let former = frames.refs[0], incumbent = frames.refs[2], candidate = frames.refs[3]
        let sibling = WindowRef(element: former.element, pid: former.pid, windowID: frames.refs[1].windowID, bundleID: former.bundleID)
        let reopening = WindowRef(element: former.element, pid: former.pid, windowID: candidate.windowID, bundleID: former.bundleID)
        let fixture = Fixture(frames: frames, replacing: reopening)
        let display = fixture.displays.displays[0], key = display.id.storageKey
        let origin = fixture.watchers.workspaceKey(key)
        let closedSlot = CGRect(x: 0, y: 0, width: 400, height: 800)
        let siblingSlot = CGRect(x: 400, y: 0, width: 300, height: 800)
        let incumbentSlot = CGRect(x: 700, y: 0, width: 300, height: 800)
        let openingFrame = CGRect(x: 100, y: 0, width: 530, height: 800)
        frames.state.withLock { state in
            state.frames[incumbent.windowID!] = incumbentSlot
            state.frames[reopening.windowID!] = openingFrame
            state.visible[key]?[11] = [incumbent.windowID!, reopening.windowID!]
            state.minimumWidths[reopening.windowID!] = 500
        }
        fixture.watchers.watch([(incumbent, incumbentSlot)], display: display)
        defer { fixture.watchers.stop() }
        fixture.watchers.workspaceStore.reserve([(former, closedSlot), (sibling, siblingSlot)], at: origin, closed: [former])
        fixture.watchers.workspaceStore.trackRestore(sibling, others: [incumbent], at: origin, rejoin: false)
        fixture.watchers.workspaceStore[origin]?.closedOutOf[former.bundleID!] = [incumbent]
        let ticket = fixture.context.capture()
        let group = [key: [incumbent]]
        let request = SplitWatchers.JoinRequest(pid: reopening.pid, trigger: "created", origin: ticket, known: group,
            groups: group, startsGroups: true, restored: true, existing: [], restoringMinimised: false, freshApp: false)

        let refused = await fixture.watchers.join(request)
        guard refused.0 == .notFound, frames.read(reopening) == openingFrame,
              fixture.watchers.workspaceStore[origin]?.closedReservations == [former],
              fixture.watchers.workspaceStore[origin]?.reserved.count == 2 else { throw Failure.rejectedJoinLostReservation }
        frames.state.withLock { $0.minimumWidths = [:] }

        let accepted = await fixture.watchers.join(request)
        guard accepted.0 == .tiled, frames.read(reopening) == closedSlot, frames.read(incumbent) == incumbentSlot,
              fixture.watchers.workspaceStore[origin]?.closedReservations.isEmpty == true,
              fixture.watchers.workspaceStore[origin]?.reserved.map(\.window) == [sibling],
              fixture.watchers.workspaceStore[origin]?.restores.map(\.window) == [sibling] else {
            throw Failure.reopenTouchedSibling
        }
        print("PASS: A reopened sibling fits its exact slot, with rollback on constraint and the minimised sibling's slot retained")
    }

    private static func verifyHandResize(_ fixture: Fixture) async throws {
        let display = fixture.displays.displays[0], group = fixture.frames.visible(display.frame)
        let dragged = group[0].window, neighbour = group[1].window
        var mouseDown = true
        let watcher = SplitWatcher(windows: fixture.windows, displays: fixture.displays, model: fixture.model,
                                   mouseButtonsPressed: { mouseDown })
        watcher.watch(group, display: display)
        defer { watcher.stop(); fixture.watchers.stop() }
        let resized = CGRect(x: 0, y: 0, width: 650, height: 800)
        fixture.frames.state.withLock { $0.frames[dragged.windowID!] = resized }
        watcher.handle(kAXResizedNotification, element: dragged.element)
        watcher.handle(kAXResizedNotification, element: dragged.element)
        mouseDown = false
        for _ in 0..<80 {
            if let split = fixture.model.settings.learnedSplits.first {
                let preferences = split.resizePreferences ?? []
                guard preferences.count == 1, preferences[0].slot.bundleID == dragged.bundleID,
                      preferences[0].count == 1,
                      preferences[0].slot.rect.absolute(in: display.visibleFrame).size == resized.size,
                      fixture.frames.read(neighbour)?.width == 350 else { throw Failure.resizeEvidenceMismatch }
                print("PASS: One hand resize records the dragged window once and excludes the following neighbour")
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure.resizeEvidenceMismatch
    }

    private enum Failure: Error {
        case reflowStillCurrent, reflowWroteAfterDisable, forgetCancelledOtherDisplay
        case reservationMissing, destroyedWindowStillReserved, rejectedJoinLostReservation, reopenTouchedSibling
        case resizeEvidenceMismatch
    }
}
