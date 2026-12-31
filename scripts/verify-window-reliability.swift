import AppKit
import os
import TesseraCore

private final class WindowFixture: Sendable {
    struct State { var frame = CGRect(x: 0,y: 0,width: 1000,height: 1000); var acceptsWrites = true; var minimumHeight: CGFloat = 0; var writes = 0 }
    let state = OSAllocatedUnfairLock(initialState: State())
    func read(_ window: WindowRef) -> CGRect? { state.withLock { $0.frame } }
    func write(_ goal: CGRect, _ window: WindowRef, _ crossing: Bool) -> Bool {
        state.withLock { s in
            guard s.acceptsWrites else { return false }
            s.writes += 1
            s.frame = CGRect(origin: goal.origin, size: CGSize(width: goal.width, height: max(goal.height, s.minimumHeight)))
            return true
        }
    }
}

extension UndoOutcome {
    /// The checks only ask whether a press of ⌃⌥Z put something back.
    var restored: Bool { if case .restored = self { true } else { false } }
}

private enum ReliabilityFailure: Error { case partialBatchUndo, commandOrder, cancelledMove, neverHappened(String) }

@main private struct VerifyWindowReliability {
    @MainActor static func main() async {
        setlinebuf(stdout)  // a crash must not take the checks before it out of a CI log
        SplitWatchers.anyMouseButtonDown = { false }  // nobody using this Mac meanwhile holds the checks up
        HandPause.anyButtonDown = { false }
        SplitWatchers.Attendance.live = .init(isAway: { false }, idleSeconds: { 0 })  // nor does locking it
        SplitWatchers.focusedWindow = { _ in nil }
        do { try await verify() }
        catch {
            FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
            exit(1)
        }
    }
    /// Waits for what the next step of a check relies on, and names it if it never happens. A fixed sleep can't promise it.
    @MainActor private static func reach(_ step: String, _ condition: () async -> Bool) async throws {
        await eventually(condition)
        guard await condition() else { throw ReliabilityFailure.neverHappened(step) }
    }
    @MainActor private static func verify() async throws {
        func context() -> WindowMutationContext {
            WindowMutationContext(topology: {
                WindowTopology(primary: 1, displays: [.init(number: 1, key: "fixture-main", bounds: CGRect(x: 0, y: 0, width: 4000, height: 1000))])
            }, workspaces: { ["fixture-main": 1] })
        }
        let fixture = WindowFixture()
        let app = NSWorkspace.shared.runningApplications.first { $0.activationPolicy == .regular } ?? NSRunningApplication.current
        // Only identity/validity is read from AX. Every frame read/write goes to the isolated fixture.
        let window = WindowRef(element: AXUIElementCreateApplication(app.processIdentifier), pid: app.processIdentifier,
                               windowID: 123456, bundleID: app.bundleIdentifier)
        let unidentified = WindowRef(element: window.element, pid: window.pid, windowID: nil, bundleID: window.bundleID)
        precondition(HelpEvent.windowIdentities([window, unidentified]) == nil)
        precondition(HelpEvent.windowIdentities([window, window]) == nil)
        let service = WindowService(readFrame: fixture.read, writeFrame: fixture.write, mutationContext: context())
        let before = CGRect(x: 0,y: 0,width: 1000,height: 1000)
        let target = CGRect(x: 500,y: 0,width: 500,height: 1000)
        // Far longer than the check, so the move is always caught partway.
        let moving = Task { await service.apply(target, to: window, primaryHeight: 1000, crossingDisplays: false, duration: 30) }
        try await reach("The first animated move left its start") { fixture.read(window).map { !WindowService.matches($0, before) } ?? false }
        let baselineBeforeUndo = ContinuousClock.now
        let cancelled = await service.undoLast()
        precondition(cancelled.restored, "Undo failed to cancel a pending move")
        let stoppedMove = await moving.value
        precondition(stoppedMove.landed == nil, "Undo came after the move had finished")
        precondition(fixture.read(window) == before, "A cancelled glide overwrote Undo")
        print("PASS: Undo cancels the first animated move")
        let refreshed = await service.placement(of: window, after: baselineBeforeUndo, primaryHeight: 1000)
        precondition(refreshed == before, "Lifecycle recovery could not see Undo-restored geometry")
        let laterBaseline = ContinuousClock.now
        let stale = await service.placement(of: window, after: laterBaseline, primaryHeight: 1000)
        precondition(stale == nil, "An older write replaced a newer observed layout")
        print("PASS: Lifecycle recovery uses newer writes without replacing newer hand layouts")

        _ = await service.apply(target, to: window, primaryHeight: 1000, crossingDisplays: false)
        fixture.state.withLock { $0.acceptsWrites = false }
        let refused = await service.undoLast()
        precondition(!refused.restored, "Refused writes reported as restored")
        fixture.state.withLock { $0.acceptsWrites = true }
        let retried = await service.undoLast()
        precondition(retried.restored, "Transient failure destroyed Undo history")
        precondition(fixture.read(window) == before)
        print("PASS: Failed Undo remains retryable")

        var delivered: [String] = []
        let firstObserver = AXWindowObservation(pid: window.pid, windows: [], notifications: []) { name, _ in
            delivered.append(name)
        }
        firstObserver.stop()
        let replacement = AXWindowObservation(pid: window.pid, windows: [], notifications: []) { name, _ in
            delivered.append(name)
        }
        firstObserver.receive(kAXWindowMiniaturizedNotification, element: window.element)
        replacement.receive(kAXWindowDeminiaturizedNotification, element: window.element)
        replacement.stop()
        replacement.receive(kAXUIElementDestroyedNotification, element: window.element)
        precondition(delivered == [kAXWindowDeminiaturizedNotification])
        print("PASS: Stopped AX refcons cannot deliver into a rapid replacement reservation")

        let workers = OperationQueue()
        workers.maxConcurrentOperationCount = 1
        let releaseWorker = DispatchSemaphore(value: 0)
        defer { releaseWorker.signal() }
        workers.addOperation { _ = releaseWorker.wait(timeout: .now() + 10) }
        let scan = WindowService.ScanCompletion(empty: -1)
        let scanState = OSAllocatedUnfairLock(initialState: (armed: false, workerRan: false, value: Optional<Int>.none))
        let caller = Task {
            let value = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    guard scan.arm(continuation) else { return }
                    workers.addOperation {
                        scanState.withLock { $0.workerRan = true }
                        scan.resume(returning: 42)
                    }
                    scanState.withLock { $0.armed = true }
                }
            } onCancel: { scan.cancel() }
            scanState.withLock { $0.value = value }
        }
        for _ in 0..<100 where !scanState.withLock({ $0.armed }) { try await Task.sleep(for: .milliseconds(10)) }
        precondition(scanState.withLock { $0.armed })
        caller.cancel()
        for _ in 0..<100 where scanState.withLock({ $0.value == nil }) { try await Task.sleep(for: .milliseconds(10)) }
        precondition(scanState.withLock { $0.value == -1 && !$0.workerRan })
        releaseWorker.signal()
        for _ in 0..<100 where !scanState.withLock({ $0.workerRan }) { try await Task.sleep(for: .milliseconds(10)) }
        precondition(scanState.withLock { $0.value == -1 && $0.workerRan })
        print("PASS: Cancelling a queued AX scan returns before the occupied worker slot becomes free")

        let coachFixture = WindowFixture()
        let coachService = WindowService(readFrame: coachFixture.read, writeFrame: coachFixture.write,
                                         mutationContext: context())
        _ = await coachService.apply(target, to: window, primaryHeight: 1000, crossingDisplays: false)
        let cardMarker = await coachService.undoMarker()
        let newBatch = await coachService.newBatch()
        let duringBatch = await coachService.undoLast(expectedMarker: cardMarker)
        precondition(!duringBatch.restored && coachFixture.read(window) == target,
                     "Coach Undo interfered with a newer batch that had yet to land")
        _ = await coachService.finishBatch(newBatch)
        let newTarget = target.offsetBy(dx: 100, dy: 0)
        _ = await coachService.apply(newTarget, to: window, primaryHeight: 1000, crossingDisplays: false)
        let staleCard = await coachService.undoLast(expectedMarker: cardMarker)
        precondition(!staleCard.restored && coachFixture.read(window) == newTarget,
                     "A stale coach card undid a newer move")
        let currentMarker = await coachService.undoMarker()
        let staleScope = coachService.mutationContext.capture()
        coachService.mutationContext.invalidateLayouts(on: ["fixture-main"])
        let staleSpace = await WindowMutationScope.$ticket.withValue(staleScope) {
            await coachService.undoLast(expectedMarker: currentMarker, expectedDisplay: "fixture-main")
        }
        precondition(!staleSpace.restored && coachFixture.read(window) == newTarget, "A stale Space consumed the card's Undo")
        let currentCard = await coachService.undoLastWithFrames(excluding: [], expectedMarker: currentMarker)
        precondition(currentCard.outcome.restored && currentCard.frames.count == 2 && coachFixture.read(window) == target,
                     "Current coach card did not restore its own move and report the affected frames")
        print("PASS: Coach Undo validates its step inside the window actor")

        // Undo of a move whose window is already back where it began: restored, with no frame changed, and still the last
        // thing that happened. It never claims to have moved the window.
        let undoDisplay = DisplayContext(id: DisplayID(vendor: 1, model: 1, serial: 1, uuid: "undo"),
                                         visibleFrame: CGRect(x: 0, y: 0, width: 4000, height: 1000),
                                         range: ColumnRange(minCols: 1, maxCols: 4, defaultCols: 4, maxRows: 2, isPortrait: false),
                                         profile: DisplayProfile(columns: 4))
        _ = await coachService.apply(newTarget, to: window, primaryHeight: 1000, crossingDisplays: false)
        coachFixture.state.withLock { $0.frame = target }
        let still = await coachService.undoLastWithFrames(excluding: [], expectedMarker: nil)
        let stillEvent = HelpEvent.undone(still, displays: [undoDisplay])
        precondition(still.outcome.restored && still.frames.isEmpty && stillEvent?.kind == .undone(windows: 0),
                     "An Undo that moved nothing went unrecorded, or claimed that it did")
        _ = await coachService.apply(newTarget, to: window, primaryHeight: 1000, crossingDisplays: false)
        let movedMarker = await coachService.latestUndoMarker
        let moved = await coachService.undoLastWithFrames(excluding: [], expectedMarker: nil)
        precondition(moved.frames.count == 2 && moved.restored.count == 1
                         && HelpEvent.undone(moved, displays: [undoDisplay])?.kind == .undone(windows: 1),
                     "Undo counted frames, not windows that it moved back")
        precondition(movedMarker != nil && moved.undoneMarker == movedMarker,
                     "Regular Undo did not report which step it restored")
        print("PASS: Undo counts each window it moved back once, and none that was already in place")

        fixture.state.withLock { $0.minimumHeight = 700 }
        let height: CGFloat = 1000
        _ = await service.apply(CGRect(x: 0,y: 0,width: 500,height: 500), to: window,
                                primaryHeight: height, crossingDisplays: false)
        precondition(fixture.read(window)?.maxY == height, "Constrained bottom window lost its bottom edge")
        print("PASS: Constrained bottom placement preserves the bottom edge")

        let constrained = WindowFixture()
        constrained.state.withLock { $0.minimumHeight = 700 }
        let constrainedService = WindowService(readFrame: constrained.read, writeFrame: constrained.write,
                                               mutationContext: context())
        let top = CGRect(x: 0, y: 500, width: 500, height: 500)
        let constrainedResult = await constrainedService.apply(top, to: window, primaryHeight: height, crossingDisplays: false)
        guard case .constrained = constrainedResult,
              constrained.state.withLock({ $0.writes }) == 2,
              constrained.read(window)?.minY == 0 else { throw ReliabilityFailure.cancelledMove }
        print("PASS: Stable constrained size uses two frame requests and verifies its top anchor")

        let delayedState = OSAllocatedUnfairLock(initialState: (frame: before, pending: Optional<CGRect>.none, writes: 0))
        let delayedService = WindowService(
            readFrame: { _ in
                delayedState.withLock { state in
                    defer { if let pending = state.pending { state.frame = pending; state.pending = nil } }
                    return state.frame
                }
            }, writeFrame: { goal, _, _ in
                delayedState.withLock { $0.pending = goal; $0.writes += 1 }
                return true
            }, mutationContext: context())
        let delayedResult = await delayedService.apply(target, to: window, primaryHeight: height, crossingDisplays: false)
        guard delayedResult.landed == target, delayedState.withLock({ $0.writes }) == 1 else {
            throw ReliabilityFailure.cancelledMove
        }
        print("PASS: A delayed exact landing needs one frame request and keeps its verified geometry")

        let fast = WindowFixture(), slow = WindowFixture()
        slow.state.withLock { $0.minimumHeight = 700 }
        let second = WindowRef(element: window.element, pid: window.pid, windowID: 123457, bundleID: window.bundleID)
        let slowWrite = Gate()
        let batchService = WindowService(readFrame: { $0.windowID == window.windowID ? fast.read($0) : slow.read($0) },
                                        writeFrame: { goal, ref, cross in
            if ref.windowID == window.windowID { return fast.write(goal,ref,cross) }
            slowWrite.pass()
            return slow.write(goal,ref,cross)
        }, mutationContext: context())
        let batch = await batchService.newBatch()
        _ = await batchService.apply(target, to: window, primaryHeight: 1000, crossingDisplays: false, batch: batch)
        slowWrite.arm()
        let remaining = Task { await batchService.apply(CGRect(x: 0,y: 0,width: 500,height: 500), to: second,
                                                        primaryHeight: 1000, crossingDisplays: false, batch: batch) }
        try await reach("The batch's second window began its write") { slowWrite.holding }
        let batchUndo = Task { await batchService.undoLast() }
        try await reach("Undo took the batch") { await batchService.cancelledBatches.contains(batch) }
        slowWrite.release()
        _ = await batchUndo.value
        let pendingMember = await remaining.value
        guard pendingMember.landed == nil, fast.read(window) == before, slow.read(second) == before else {
            throw ReliabilityFailure.partialBatchUndo
        }
        print("PASS: One Undo restores completed and pending members of a tile batch")

        let unmerged = await batchService.newBatch()
        _ = await batchService.apply(target, to: window, primaryHeight: height, crossingDisplays: false, batch: unmerged)
        _ = await batchService.apply(target, to: second, primaryHeight: height, crossingDisplays: false, batch: unmerged)
        let rolledBack = await batchService.undoLast()
        let finished = await batchService.finishBatch(unmerged)
        guard rolledBack.restored, finished.cancelled, finished.undoMarker == nil,
              fast.read(window) == before, slow.read(second) == before else { throw ReliabilityFailure.partialBatchUndo }
        print("PASS: Undo restores both completed batch members before Tile finalises the group")

        let orderFast = WindowFixture(), orderSlow = WindowFixture()
        orderSlow.state.withLock { $0.minimumHeight = 700 }
        // Another app's window, so holding its write doesn't hold up the newer move's.
        let otherApp = WindowRef(element: window.element, pid: window.pid + 1, windowID: 123457, bundleID: window.bundleID)
        let olderWrite = Gate()
        let orderedService = WindowService(readFrame: { $0.windowID == window.windowID ? orderFast.read($0) : orderSlow.read($0) },
                                          writeFrame: { goal,ref,cross in
            if ref.windowID == window.windowID { return orderFast.write(goal,ref,cross) }
            olderWrite.pass()
            return orderSlow.write(goal,ref,cross)
        }, mutationContext: context())
        let orderedBatch = await orderedService.newBatch()
        _ = await orderedService.apply(target, to: window, primaryHeight: 1000, crossingDisplays: false, batch: orderedBatch)
        olderWrite.arm()
        let older = Task { await orderedService.apply(CGRect(x: 0,y: 0,width: 500,height: 500), to: otherApp,
                                                      primaryHeight: 1000, crossingDisplays: false, batch: orderedBatch) }
        try await reach("The older tile began its write") { olderWrite.holding }
        _ = await orderedService.apply(CGRect(x: 250,y: 0,width: 600,height: 1000), to: window,
                                       primaryHeight: 1000, crossingDisplays: false)
        _ = await orderedService.undoLast()
        let latestWasUndoneFirst = orderFast.read(window) == target && olderWrite.holding
        olderWrite.release()
        _ = await older.value
        guard latestWasUndoneFirst else { throw ReliabilityFailure.commandOrder }
        print("PASS: Newer standalone move undoes before an older pending tile")

        // A busy Mac can hold up a move's first write. Cancelled before it, the move has changed nothing and leaves nothing to
        // undo; cancelled once the window is on its way, however late that is, Undo puts the window back.
        for partway in [false, true] {
            let cancelledFixture = WindowFixture(), busy = Gate()
            let cancelledService = WindowService(readFrame: cancelledFixture.read, writeFrame: cancelledFixture.write, mutationContext: context())
            busy.arm()
            FrameWriteLane.queue(for: window.pid).async { busy.pass() }
            try await reach("The app was busy") { busy.holding }
            let interrupted = Task { await cancelledService.apply(target, to: window, primaryHeight: 1000,
                                                                   crossingDisplays: false, duration: 30) }
            try await reach("The move began") { await cancelledService.isMoving(WindowService.key(for: window)) }
            if partway {
                busy.release()
                try await reach("The move left its start") { cancelledFixture.read(window).map { !WindowService.matches($0, before) } ?? false }
            }
            interrupted.cancel()
            if !partway { busy.release() }
            let result = await interrupted.value
            guard result.landed == nil, let stoppedAt = cancelledFixture.read(window), !WindowService.matches(stoppedAt, target),
                  WindowService.matches(stoppedAt, before) != partway,
                  partway || cancelledFixture.state.withLock({ $0.writes }) == 0 else { throw ReliabilityFailure.cancelledMove }
            let undoCancelled = await cancelledService.undoLast()
            guard undoCancelled.restored == partway, cancelledFixture.read(window) == before else { throw ReliabilityFailure.cancelledMove }
        }
        print("PASS: A move cancelled before its first write leaves nothing to undo")
        print("PASS: Cancelling partial motion preserves its Undo entry")

        let lifecycle = WindowLifecycleMonitor(existingWindows: [42: [10]])
        var created: [pid_t] = []
        lifecycle.onCreated = { pid, _, _ in created.append(pid) }
        lifecycle.created(42, windowID: 10)
        precondition(created.isEmpty, "Unhiding an existing window was treated as new")
        lifecycle.created(42, windowID: 11)
        lifecycle.created(42, windowID: 11)
        precondition(created == [42], "A genuine new window was dropped or duplicated")
        print("PASS: Existing-window announcements are ignored; genuine new windows still join")

        // Finding #12: bounded off-main reconciliation prunes stale IDs without wiping newly discovered windows.
        final class SnapshotGate: Sendable {
            private let state = OSAllocatedUnfairLock(initialState: (
                calls: 0, entered: false,
                continuation: Optional<CheckedContinuation<[pid_t: Set<CGWindowID>]?, Never>>.none
            ))
            var calls: Int { state.withLock { $0.calls } }
            var entered: Bool { state.withLock { $0.entered } }
            func awaitSnapshot() async -> [pid_t: Set<CGWindowID>]? {
                await withCheckedContinuation { continuation in
                    state.withLock {
                        $0.calls += 1
                        $0.entered = true
                        $0.continuation = continuation
                    }
                }
            }
            func resume(_ snapshot: [pid_t: Set<CGWindowID>]?) {
                let continuation = state.withLock { state -> CheckedContinuation<[pid_t: Set<CGWindowID>]?, Never>? in
                    let value = state.continuation
                    state.continuation = nil
                    state.entered = false
                    return value
                }
                continuation?.resume(returning: snapshot)
            }
        }
        let snapshotGate = SnapshotGate()
        let reconciledMonitor = WindowLifecycleMonitor(
            existingWindows: [42: [10, 11, 12]],
            windowSnapshot: { _ in await snapshotGate.awaitSnapshot() },
            reconcileInterval: .zero, minReconcileInterval: .zero, reconcileSizeThreshold: 2)
        var createdDuringReconcile: [CGWindowID] = []
        reconciledMonitor.onCreated = { _, id, _ in if let id { createdDuringReconcile.append(id) } }
        reconciledMonitor.reconcileKnownWindowsIfNeeded()
        for _ in 0..<80 where !snapshotGate.entered { try await Task.sleep(for: .milliseconds(10)) }
        precondition(snapshotGate.entered, "Off-main lifecycle reconciliation never began")
        reconciledMonitor.created(42, windowID: 13)
        reconciledMonitor.remember([WindowRef(element: window.element, pid: 42, windowID: 14, bundleID: "test.life")])
        snapshotGate.resume([42: [11]])
        for _ in 0..<80 where reconciledMonitor.isReconciling { try await Task.sleep(for: .milliseconds(10)) }
        precondition(createdDuringReconcile == [13] && reconciledMonitor.windowIDs(42) == [11, 13, 14],
                     "Off-main reconciliation either failed to prune stale IDs or wiped in-flight discoveries")
        // A nil/empty WindowServer snapshot must never wipe known windows.
        reconciledMonitor.reconcileKnownWindowsIfNeeded()
        for _ in 0..<80 where !snapshotGate.entered { try await Task.sleep(for: .milliseconds(10)) }
        snapshotGate.resume(nil)
        for _ in 0..<80 where reconciledMonitor.isReconciling { try await Task.sleep(for: .milliseconds(10)) }
        precondition(reconciledMonitor.windowIDs(42) == [11, 13, 14], "Empty WindowServer snapshot wiped knownWindows")
        let throttledGate = SnapshotGate()
        let throttledMonitor = WindowLifecycleMonitor(
            existingWindows: [42: [10, 11]],
            windowSnapshot: { _ in await throttledGate.awaitSnapshot() },
            reconcileInterval: .seconds(300), minReconcileInterval: .seconds(30), reconcileSizeThreshold: 256)
        throttledMonitor.reconcileKnownWindowsIfNeeded()
        precondition(throttledGate.calls == 0 && !throttledMonitor.isReconciling,
                     "Lifecycle reconciliation ignored interval/size throttling")
        print("PASS: WindowLifecycleMonitor reconciles stale IDs off-main while preserving in-flight discoveries and throttling")

        // Finding #4: a stale off-actor on-screen scan must never clear newer `orderedOut` close evidence.
        final class ScanGate: Sendable {
            private let state = OSAllocatedUnfairLock(initialState: (
                entered: false, continuation: Optional<CheckedContinuation<[CGWindowID], Never>>.none
            ))
            var entered: Bool { state.withLock { $0.entered } }
            func wait() async -> [CGWindowID] {
                await withCheckedContinuation { continuation in
                    state.withLock {
                        $0.entered = true
                        $0.continuation = continuation
                    }
                }
            }
            func resume(_ ids: [CGWindowID]) {
                let continuation = state.withLock { state -> CheckedContinuation<[CGWindowID], Never>? in
                    let value = state.continuation
                    state.continuation = nil
                    state.entered = false
                    return value
                }
                continuation?.resume(returning: ids)
            }
        }
        let orderedOutService = WindowService(readFrame: fixture.read, writeFrame: fixture.write, mutationContext: context())
        let idOld: CGWindowID = 990_001, idNew: CGWindowID = 990_002, idRemarked: CGWindowID = 990_003
        await orderedOutService.markOrderedOut([idOld, idRemarked])
        let scanGate = ScanGate()
        let staleScan = Task {
            await orderedOutService.withOrderedOutScan {
                let ids = await scanGate.wait()
                return ((), ids)
            }
        }
        for _ in 0..<80 where !scanGate.entered { try await Task.sleep(for: .milliseconds(10)) }
        precondition(scanGate.entered, "Off-actor orderedOut scan never began")
        // Mark `idNew` and re-mark `idRemarked` AFTER the scan started capturing its generation.
        await orderedOutService.markOrderedOut([idNew, idRemarked])
        scanGate.resume([idOld, idNew, idRemarked])
        await staleScan.value
        let afterStale = await orderedOutService.orderedOut
        precondition(afterStale[idOld] == nil && afterStale[idNew] != nil && afterStale[idRemarked] != nil,
                     "Stale off-actor scan cleared newer orderedOut close evidence")
        // A fresh scan started after the newer marks clears them once observed back on screen.
        await orderedOutService.withOrderedOutScan { ((), [idNew, idRemarked]) }
        let afterFresh = await orderedOutService.orderedOut
        precondition(afterFresh.isEmpty, "Fresh on-screen scan failed to clear older orderedOut marks")
        print("PASS: Stale off-actor window scans never clear newer orderedOut close evidence")

        let shrunk = CGRect(x: 0, y: 400, width: 500, height: 600)
        let right = CGRect(x: 500, y: 0, width: 500, height: 1000)
        let background = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let hiddenOutsider = CGRect(x: 20, y: 20, width: 200, height: 200)
        let watchedStack = [(frame: shrunk, z: 0), (frame: right, z: 1)]
        precondition(!WindowService.watchedTilesFullyCover(background, at: 2, watched: watchedStack))
        precondition(!WindowService.watchedTilesFullyCover(hiddenOutsider, at: 3, watched: watchedStack))
        precondition(WindowService.watchedTilesFullyCover(hiddenOutsider, at: 3,
                                                            watched: watchedStack + [(background, 2)]))
        precondition(WindowVisibility.exposedIndices([shrunk, right, background, hiddenOutsider]) == [0, 1, 2])
        print("PASS: Watched-window scans retain a partially exposed background window as an occluder")

        let model = SettingsModel()
        let displays = DisplayService(settings: { model.settings })
        let display = DisplayContext(
            id: DisplayID(vendor: 1, model: 2, serial: 3, uuid: nil),
            visibleFrame: CGRect(x: 0, y: 0, width: 2000, height: 1000),
            range: ColumnRange(minCols: 2, maxCols: 2, defaultCols: 2, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 2, gap: 0, padding: 0))
        let watcher = SplitWatcher(windows: service, displays: displays, model: model)
        let watched = [(window: window, frame: before), (window: second, frame: target)]
        var closedGroups: [[WindowRef]] = []
        watcher.onWindowClosed = { group, _, _, _ in closedGroups.append(group.map(\.window)) }
        model.settings.splitOnMinimise = .leaveSpace
        watcher.watch(watched, display: display)
        watcher.closed(minimised: true)
        precondition(closedGroups.isEmpty && watcher.watched.isEmpty,
                     "State reconciliation ignored the leave-space setting")
        print("PASS: Reconciled minimisation respects leaving the space empty")
        model.settings.splitOnMinimise = .retile
        watcher.watch(watched, display: display)
        watcher.closed(minimised: true)
        precondition(closedGroups == [[window, second]],
                     "A removal before delayed baseline refresh lost the original group")
        watcher.closed(minimised: true)
        precondition(closedGroups.count == 1, "Duplicate removal processed the same group twice")
        print("PASS: Immediate removal retains the group and is processed once")

        try await VerifyUndoLearning.run()
        try await VerifyPlacementUndo.run()
        try await VerifyUndoRaces.run()
        try await VerifyRedo.run()
        try await VerifyCommandTakeover.run()
        try await VerifyHelpOutcomes.run()
        try await VerifyHelpReports.run()
        try await VerifyConstrainedRow.run()
        try await VerifyCompactTiling.run()
        try await VerifySplitLifecycle.run()
        try await VerifyClosePriority.run()
        try await VerifySnapBalancing.run()
        try await VerifySnapPreview.run()
        try await VerifySplitReopen.run()
        try await VerifySavedSplits.run()
        try await VerifyPausedTiling.run()
        try await VerifyLayouts.run()
        try await VerifyDeskRecorder.run()
        try await VerifyDeskHistory.run()
        try await VerifyDeskFile.run()
        try await VerifyArrangeByHand.run()
        try await VerifyBlockedRecovery.run()
        try await VerifyObstructedClose.run()
        try await VerifyHeldMouse.run()
        try await VerifyMouseDuringMove.run()
        try await VerifyDragLimits.run()
        try await VerifyWindowDrags.run()
        try await VerifyIdleChecks.run()
        try await VerifySoloLayout.run()
        try await VerifyWindowContext.run()
        try await VerifyWorkspaceRecovery.run()
        try await VerifyWindowPolicies.run()
        try await VerifyWorkspaceTransactions.run()
        try await VerifyPendingSplitLifecycle.run()
        try await DisplayPlacementChecks.verify()
    }
}

// Presentation-only dependencies of SplitWatcher and CommandExecutor; these paths do not run in the checks above.
@MainActor enum SplitLabel {
    static func apps(_ key: SplitKey) -> String { key.apps.joined(separator: ", ") }
    static func display(_ key: SplitKey, displays: [DisplayContext]) -> String { key.display }
}
// Permission prompting is outside this isolated state-machine executable.
@MainActor enum Permissions {
    static let isAccessibilityTrusted = true
}
enum SettingsPane { case splits }
@MainActor final class WindowPresenter {
    func showSettings(pane: SettingsPane? = nil) {}
}
@MainActor enum ExcludedAppsPane {
    static func name(for bundleID: String) -> String { bundleID }
}
extension Target {
    var summary: String { previewSummary }
}
extension Hotkey {
    var isNone: Bool { true }
    var displayString: String { "" }
}
extension TesseraSettings {
    var activeTheme: Theme { .default }
}
