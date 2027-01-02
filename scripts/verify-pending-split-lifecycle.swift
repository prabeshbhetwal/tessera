import AppKit
import os
import TesseraCore

@MainActor enum VerifyPendingSplitLifecycle {
    private final class NextWriteGate: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (armed: false, entered: false))
        private let proceed = DispatchSemaphore(value: 0)
        let window: WindowRef

        init(window: WindowRef) { self.window = window }
        func arm() { state.withLock { $0.armed = true } }
        var entered: Bool { state.withLock { $0.entered } }
        func release() { proceed.signal() }

        func pauseIfArmed(_ candidate: WindowRef) {
            guard candidate == window, state.withLock({ state in
                guard state.armed else { return false }
                state.armed = false
                state.entered = true
                return true
            }) else { return }
            _ = proceed.wait(timeout: .now() + 5)
        }
    }

    @MainActor private struct Fixture {
        let frames: WorkspaceFixture
        let model: SettingsModel
        let context: WindowMutationContext
        let windows: WindowService
        let displays: DisplayService
        let watchers: SplitWatchers

        init(frames: WorkspaceFixture, replacing replacement: WindowRef? = nil, writeGate: NextWriteGate? = nil) {
            self.frames = frames
            let model = SettingsModel()
            model.settings.snapSeconds = 0
            model.settings.splitOnMinimise = .leaveSpace
            model.settings.splitOnCloseKeepsRunning = .retile
            self.model = model
            context = WindowMutationContext(topology: frames.topology, workspaces: frames.spaces)
            windows = WindowService(readFrame: frames.read, writeFrame: { goal, ref, crossing in
                    writeGate?.pauseIfArmed(ref)
                    return frames.write(goal, ref, crossing)
                },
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
        try await verifyMinimisedClose(Fixture(frames: WorkspaceFixture(elementPID: pid)), scannedAgain: true)
        try await verifyRestoreBeforeRegistration(Fixture(frames: WorkspaceFixture(elementPID: pid)))
        try await verifyReopenedSlot(WorkspaceFixture(elementPID: pid))
        try verifyTwoReopenedSlots(fixture.frames)
        try await verifyHandResize(Fixture(frames: WorkspaceFixture(elementPID: pid)))
    }

    private static func verifyRestoreBeforeRegistration(_ fixture: Fixture) async throws {
        let display = fixture.displays.displays[0]
        let key = display.id.storageKey
        let window = fixture.frames.refs[0]
        let origin = fixture.watchers.workspaceKey(key)
        fixture.watchers.watch(fixture.frames.visible(display.frame), display: display)
        defer { fixture.watchers.stop() }
        let watcher = fixture.watchers.watchers[key]!
        let base = watcher.onReserveMinimised
        let restored = OSAllocatedUnfairLock(initialState: false)
        fixture.watchers.minimisedWindows.initialNotice = { candidate in
            candidate == window && restored.withLock({ $0 }) ? kAXWindowDeminiaturizedNotification : nil
        }
        var resume: CheckedContinuation<Void, Never>?
        watcher.onReserveMinimised = { refs, key in
            await withCheckedContinuation { resume = $0 }
            await base?(refs, key)
        }

        watcher.handle(kAXWindowMiniaturizedNotification, element: window.element)
        for _ in 0..<100 where resume == nil { try await Task.sleep(for: .milliseconds(10)) }
        precondition(resume != nil, "Reservation failed to enter the controlled suspension")
        restored.withLock { $0 = true }
        resume?.resume()
        // Wait for registration and its reconciliation, rather than assuming the reservation was never inserted.
        for _ in 0..<200 {
            let record = fixture.watchers.workspaceStore[origin]
            if !watcher.isReservingMinimised,
               record?.restores.contains(where: { $0.window == window }) == false,
               record?.reserved.contains(where: { $0.window == window }) == false { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(!watcher.isReservingMinimised)
        precondition(fixture.watchers.workspaceStore[origin]?.restores.isEmpty == true)
        precondition(fixture.watchers.workspaceStore[origin]?.reserved.isEmpty == true)
        precondition(fixture.frames.state.withLock { $0.writes.isEmpty })
        print("PASS: Restoring during a suspended Leave Space reservation reconciles after registration")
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

    /// `scannedAgain`: a Space change interrupts the release, and the next scan finds the window gone but still "minimised".
    private static func verifyMinimisedClose(_ fixture: Fixture, scannedAgain: Bool = false) async throws {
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
        if scannedAgain { await fixture.watchers.reserveMembers([minimised], on: origin.display, minimised: true) }
        let full = CGRect(x: 0, y: 0, width: 1000, height: 800)
        for _ in 0..<100 {
            if fixture.frames.read(survivor) == full,
               fixture.watchers.workspaceStore[origin]?.reserved.isEmpty == true,
               fixture.watchers.workspaceStore[origin]?.restores.isEmpty == true {
                print(scannedAgain ? "PASS: A destroyed window that still reads as minimised isn't kept for its return"
                    : "PASS: A minimised window's destruction releases its gap even when its app remains open")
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
        let gate = NextWriteGate(window: reopening)
        let fixture = Fixture(frames: frames, replacing: reopening, writeGate: gate)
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
        guard refused.0 == .stopped, refused.1 == "wontFit", frames.read(reopening) == openingFrame,
              fixture.watchers.workspaceStore[origin]?.closedReservations == [former],
              fixture.watchers.workspaceStore[origin]?.reserved.count == 2 else { throw Failure.rejectedJoinLostReservation }
        frames.state.withLock { $0.minimumWidths = [:] }

        gate.arm()
        let joining = Task { await fixture.watchers.join(request) }
        for _ in 0..<200 where !gate.entered { try await Task.sleep(for: .milliseconds(15)) }
        guard gate.entered else {
            gate.release()
            _ = await joining.value
            throw Failure.joinWriteNotStarted
        }
        // The newly opening window minimises while its attempted placement is awaiting AX.
        fixture.watchers.workspaceStore.trackRestore(reopening, others: [incumbent], at: origin, rejoin: false)
        frames.state.withLock { $0.visible[key]?[11] = [incumbent.windowID!] }
        gate.release()
        let superseded = await joining.value
        guard superseded.0 == .notFound, frames.read(reopening) == openingFrame,
              fixture.watchers.workspaceStore[origin]?.closedReservations == [former],
              fixture.watchers.workspaceStore[origin]?.restores.map(\.window) == [sibling, reopening],
              fixture.watchers.watchers[key]?.watched == [incumbent] else { throw Failure.staleJoinReplacedCohort }
        print("PASS: A minimisation during join invalidates publication and rolls back its own write")
        fixture.watchers.workspaceStore.consumeRestores([reopening], at: origin)
        frames.state.withLock { $0.visible[key]?[11] = [incumbent.windowID!, reopening.windowID!] }

        let revision = fixture.watchers.workspaceStore[origin]?.revision
        let replacement = fixture.watchers.workspaceStore[origin]?.reopenedReservations(
            for: [(reopening, openingFrame)], into: ticket.topology) ?? []
        let stale = await fixture.windows.moveTogether([(reopening, closedSlot)], primaryHeight: 800, duration: 0,
            undoingIfRefused: [openingFrame], requiringExactLandings: true, publish: { verified, commit in
                fixture.watchers.workspaceStore.trackRestore(reopening, others: [incumbent], at: origin, rejoin: false)
                commit.publish { claim in
                    fixture.watchers.publishJoinedGroup([(incumbent, incumbentSlot), (reopening, verified[0])],
                        joined: [reopening], replacing: replacement, display: display, ticket: ticket, revision: revision,
                        claim: claim)
                }
            })
        guard stale.landed == [nil], frames.read(reopening) == openingFrame,
              fixture.watchers.workspaceStore[origin]?.closedReservations == [former],
              fixture.watchers.watchers[key]?.watched == [incumbent] else { throw Failure.staleJoinReplacedCohort }
        fixture.watchers.workspaceStore.consumeRestores([reopening], at: origin)
        print("PASS: A cohort change at final publication rolls back verified landings")

        let accepted = await fixture.watchers.join(request)
        guard accepted.0 == .tiled, frames.read(reopening) == closedSlot, frames.read(incumbent) == incumbentSlot,
              fixture.watchers.workspaceStore[origin]?.closedReservations.isEmpty == true,
              fixture.watchers.workspaceStore[origin]?.reserved.map(\.window) == [sibling],
              fixture.watchers.workspaceStore[origin]?.restores.map(\.window) == [sibling] else {
            throw Failure.reopenTouchedSibling
        }
        print("PASS: A reopened sibling fits its exact slot, with rollback on constraint and the minimised sibling's slot retained")
    }

    private static func verifyTwoReopenedSlots(_ fixture: WorkspaceFixture) throws {
        let first = fixture.refs[0]
        func sibling(_ id: CGWindowID) -> WindowRef {
            WindowRef(element: first.element, pid: first.pid, windowID: id, bundleID: first.bundleID)
        }
        let second = sibling(590001), minimised = sibling(590002), replacement = sibling(590003)
        let left = CGRect(x: 0, y: 0, width: 250, height: 800)
        let centre = CGRect(x: 250, y: 0, width: 250, height: 800)
        let right = CGRect(x: 500, y: 0, width: 250, height: 800)
        let key = SplitWorkspaceStore.Key(display: WorkspaceFixture.a, space: 11), cache = SplitWorkspaceStore()
        cache.remember([], at: key, topology: fixture.topology(), baselineAt: .now)
        cache.reserve([(first, left), (second, centre), (minimised, right)], at: key, closed: [first, second])
        cache.trackRestore(minimised, others: [], at: key, rejoin: false)
        let matches = cache[key]?.reopenedReservations(for: [(replacement, centre), (second, left)], into: fixture.topology()) ?? []
        guard matches.count == 2,
              matches.contains(where: { $0.window == second && $0.previous == second && $0.frame == centre }),
              matches.contains(where: { $0.window == replacement && $0.previous == first && $0.frame == left }) else {
            throw Failure.reopenedSlotsNotUnique
        }
        cache.consumeJoin([replacement, second], replacing: matches, at: key)
        guard cache[key]?.reserved.map(\.window) == [minimised] else { throw Failure.reopenedSlotsNotUnique }
        print("PASS: Same-app windows reclaim each closed slot once, with exact window identity first")

        // Closed in reverse alphabetical order, so the name says nothing about the age.
        for index in (0..<33).reversed() { cache[key]?.closedOutOf[String(format: "app.%02d", index)] = [minimised] }
        let kept = cache[key]?.closedOutOf ?? [:]
        guard kept.count == 32, kept["app.32"] == nil, kept["app.00"] != nil else { throw Failure.forgotNewestClosed }
        print("PASS: Past the limit, the app closed longest ago is forgotten first")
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
        case forgotNewestClosed, reflowStillCurrent, reflowWroteAfterDisable, forgetCancelledOtherDisplay
        case reservationMissing, destroyedWindowStillReserved, rejectedJoinLostReservation, reopenTouchedSibling
        case joinWriteNotStarted, staleJoinReplacedCohort, reopenedSlotsNotUnique, resizeEvidenceMismatch
    }
}
