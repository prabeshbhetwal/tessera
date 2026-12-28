import AppKit
import os
import TesseraCore

/// Landing checks, Undo ordering and what a refused or undone move leaves behind (PRO-175 items 5 to 11).
enum VerifyPlacementUndo {
    private typealias Fixture = ExecutorFixture

    @MainActor static func run() async throws {
        let checks = CheckList()
        await sizeOnlyMove(checks)
        await undoLeavesTheActorFree(checks)
        await newerMoveOutlivesUndo(checks)
        await undoDuringClaimedJoin(checks)
        await undoAfterJoin(checks)
        await refusedSnapKeepsGroup(checks)
        unreadableWindowsAreCounted(checks)
        await undoCallsOffScanningTile(checks)
        try checks.finish()
    }

    // MARK: - 5

    @MainActor private static func sizeOnlyMove(_ checks: CheckList) async {
        let windows = ClosePriorityFixture([("fixture.a", Fixture.rect(0, 1000))], frontToBack: [0])
        // The app takes the size and ignores the position.
        let stubborn = Fixture(windows, write: { frame, window, crossing in
            let here = windows.read(window)!.origin
            return windows.write(CGRect(origin: here, size: frame.size), window, crossing)
        })
        defer { stubborn.watchers.stop() }
        let result = await stubborn.service.apply(Fixture.rect(1920, 1920), to: windows.windows[0], primaryHeight: 1000,
                                                  crossingDisplays: false)
        checks.expect(result.failed, "A window that only changed size is reported as refused, not applied")
        _ = await stubborn.service.undoLast()
        checks.expect(stubborn.frame(0).width == 1000, "Undo still puts back the size a refused move changed")

        let wide = ClosePriorityFixture([("fixture.a", Fixture.rect(0, 2400))], frontToBack: [0], minimumWidths: [0: 2400])
        let constrained = Fixture(wide)
        defer { constrained.watchers.stop() }
        let landed = await constrained.service.apply(Fixture.rect(1920, 1920), to: wide.windows[0], primaryHeight: 1000,
                                                     crossingDisplays: false)
        checks.expect(landed == .constrained(Fixture.rect(1440, 2400)),
                      "A minimum-size window anchored to the targeted edge still counts as placed")
    }

    // MARK: - 6

    @MainActor private static func undoLeavesTheActorFree(_ checks: CheckList) async {
        let windows = ClosePriorityFixture([("fixture.a", Fixture.rect(0, 1000)), ("fixture.b", Fixture.rect(1000, 1000))],
                                           frontToBack: [0, 1])
        let gate = Gate(), slow = windows.windows[0]
        let fixture = Fixture(windows, write: { frame, window, crossing in
            if window == slow { gate.pass() }
            return windows.write(frame, window, crossing)
        })
        defer { fixture.watchers.stop() }
        let service = fixture.service
        for (index, x) in [(1, 2000), (0, 500)] {
            _ = await service.apply(Fixture.rect(CGFloat(x), 1000), to: windows.windows[index], primaryHeight: 1000, crossingDisplays: false)
        }
        gate.arm()
        let first = Task { await fixture.undo() }
        await gate.waitUntilHolding()
        let second = Task { await fixture.undo() }
        _ = await service.frame(of: windows.windows[1])
        checks.expect(gate.holding, "A slow app's Undo leaves the window service free to answer")
        await eventually { !fixture.executor.undoWaiters.isEmpty }
        let held = fixture.frame(1).minX == 2000
        gate.release()
        let bothWorked = await [first.value, second.value] == [true, true]
        checks.expect(held && bothWorked && fixture.frame(0).minX == 0 && fixture.frame(1).minX == 1000,
                      "A second Undo waits for the first and then takes the step before it")
    }

    @MainActor private static func newerMoveOutlivesUndo(_ checks: CheckList) async {
        let windows = ClosePriorityFixture([("fixture.a", Fixture.rect(0, 1000))], frontToBack: [0])
        let gate = Gate()
        let fixture = Fixture(windows, write: { frame, window, crossing in
            // Only the restore is slow: its write leaves for x = 0.
            if frame.minX == 0 { gate.pass() }
            return windows.write(frame, window, crossing)
        })
        defer { fixture.watchers.stop() }
        let service = fixture.service, window = windows.windows[0]
        func move(_ x: CGFloat) async -> ApplyResult {
            await service.apply(Fixture.rect(x, 1000), to: window, primaryHeight: 1000, crossingDisplays: false)
        }
        _ = await move(500)
        gate.arm()
        let undo = Task { await service.undoLast() }
        await gate.waitUntilHolding()
        let newer = Task { await move(2000) }
        await eventually { await !service.inFlight.isEmpty }
        gate.release()
        let undone = await undo.value
        _ = await newer.value
        let again = await service.undoLast().restored
        guard case .overtaken = undone else { return checks.expect(false, "An Undo a newer move overtook says so") }
        checks.expect(again && fixture.frame(0).minX == 0,
                      "A move made while Undo is still writing undoes to where Undo was putting the window")
    }

    // MARK: - 7

    /// Two watched tiles beside a slot kept for a closed window, and a newcomer of the same app over them.
    @MainActor private static func reopening(onTopologyRead: @escaping @Sendable () -> Void = {},
                                             write: ((ClosePriorityFixture) -> Fixture.Write)? = nil) -> Fixture {
        let windows = ClosePriorityFixture([
            ("fixture.a", Fixture.rect(0, 1280)), ("fixture.b", Fixture.rect(1280, 1280)),
            ("fixture.c", CGRect(x: 600, y: 200, width: 900, height: 500)), ("fixture.c", Fixture.rect(2560, 1280)),
        ], frontToBack: [2, 0, 1])
        let fixture = Fixture(windows, write: write?(windows), onTopologyRead: onTopologyRead)
        fixture.model.settings.learnSplits = true
        fixture.watchers.watch([0, 1].map { (windows.windows[$0], fixture.frame($0)) }, display: fixture.display)
        fixture.watchers.workspaceStore.reserve([(windows.windows[3], fixture.frame(3))], at: fixture.origin,
                                                closed: [windows.windows[3]])
        return fixture
    }

    @MainActor private static func join(_ fixture: Fixture) async -> String {
        let windows = fixture.windows.windows, members = [windows[0], windows[1]]
        let ticket = fixture.service.mutationContext.capture()
        return await fixture.watchers.join(.init(
            pid: windows[2].pid, trigger: "check", origin: ticket, known: [fixture.key: members], groups: [fixture.key: members],
            startsGroups: false, restored: false, existing: [], restoringMinimised: false, freshApp: false)).1
    }

    @MainActor private static func isBeforeJoin(_ fixture: Fixture) -> Bool {
        let windows = fixture.windows.windows, record = fixture.watchers.workspaceStore[fixture.origin]
        return fixture.watchers.watchers[fixture.key]?.watched.contains(windows[2]) != true
            && record?.group.map(\.window) == [windows[0], windows[1]]
            && record?.reserved.map(\.window) == [windows[3]] && record?.closedReservations == [windows[3]]
            && fixture.frame(2) == CGRect(x: 600, y: 200, width: 900, height: 500)
    }

    @MainActor private static func undoDuringClaimedJoin(_ checks: CheckList) async {
        // The publication reads the topology twice on the main thread: before its claim, and again while it watches the
        // group. Undo runs to its end inside the second read, so it always meets a claimed commit.
        struct Trigger { var armed = false, reads = 0; var service: WindowService? }
        let trigger = OSAllocatedUnfairLock(initialState: Trigger())
        let fixture = reopening(onTopologyRead: {
            guard Thread.isMainThread else { return }
            let service = trigger.withLock { state -> WindowService? in
                guard state.armed else { return nil }
                state.reads += 1
                guard state.reads == 2 else { return nil }
                state.armed = false
                return state.service
            }
            guard let service else { return }
            let done = DispatchSemaphore(value: 0)
            Task.detached { _ = await service.undoLast(); done.signal() }
            _ = done.wait(timeout: .now() + 2)
        }, write: { windows in
            { frame, window, crossing in
                if window == windows.windows[2] { trigger.withLock { if $0.service != nil, $0.reads == 0 { $0.armed = true } } }
                return windows.write(frame, window, crossing)
            }
        })
        defer { fixture.watchers.stop() }
        trigger.withLock { $0.service = fixture.service }
        _ = await join(fixture)
        checks.expect(trigger.withLock { $0.reads } == 2 && isBeforeJoin(fixture),
                      "Undo during a claimed join gives back the group, its watch and the reserved slot")
    }

    @MainActor private static func undoAfterJoin(_ checks: CheckList) async {
        let fixture = reopening()
        defer { fixture.watchers.stop() }
        let outcome = await join(fixture)
        let joined = outcome == "tiled" && fixture.frame(2) == Fixture.rect(2560, 1280)
            && fixture.watchers.workspaceStore[fixture.origin]?.reserved.isEmpty == true
        _ = await fixture.undo()
        let straightAway = isBeforeJoin(fixture)
        try? await Task.sleep(for: .milliseconds(500))
        checks.expect(joined && straightAway && isBeforeJoin(fixture),
                      "Undo after a finished join gives back the group and the reserved slot, and re-arming keeps it")
    }

    // MARK: - 8

    @MainActor private static func refusedSnapKeepsGroup(_ checks: CheckList) async {
        for rebalances in [false, true] {
            let windows = ClosePriorityFixture([
                ("fixture.a", Fixture.rect(0, 1280)), ("fixture.b", Fixture.rect(1280, 1280)), ("fixture.c", Fixture.rect(2560, 1280)),
            ], frontToBack: [0, 1])
            let fixture = Fixture(windows, write: { _, _, _ in false })
            defer { fixture.watchers.stop() }
            fixture.model.settings.splitRebalancesOnSnap = rebalances
            let watchers = fixture.watchers, origin = fixture.origin
            watchers.watch(windows.visible(), display: fixture.display)
            watchers.workspaceStore.reserve([(windows.windows[2], fixture.frame(2))], at: origin, closed: [windows.windows[2]])
            watchers.workspaceStore[origin]?.recoveryPending = true
            let result = await fixture.snap(0, to: CGRect(x: 1280, y: 500, width: 1920, height: 500))
            let record = watchers.workspaceStore[origin]
            checks.expect(result.failed && record?.group.count == 2 && record?.reserved.map(\.window) == [windows.windows[2]]
                              && record?.recoveryPending == true && watchers.pendingResumes[fixture.key] != nil,
                          "A refused \(rebalances ? "balanced" : "plain") snap keeps the group, its reserved slot and its pending fill")
        }
    }

    // MARK: - 9

    @MainActor private static func unreadableWindowsAreCounted(_ checks: CheckList) {
        func snapshot(minimised: Bool = false, subrole: String? = kAXStandardWindowSubrole, frame: CGRect?) -> AX.WindowSnapshot {
            .init(minimized: minimised, fullScreen: false, subrole: subrole, frame: frame, zoomButton: nil)
        }
        let frame = Fixture.rect(0, 1000)
        func reading(_ value: AX.WindowSnapshot?, exists: Bool = true) -> WindowInspection.Reading {
            WindowInspection.reading(value, stillExists: { exists })
        }
        checks.expect(reading(snapshot(frame: frame)) == .standard(frame) && reading(nil) == .unreadable
                          && reading(snapshot(frame: nil)) == .unreadable && reading(nil, exists: false) == .ineligible
                          && reading(snapshot(minimised: true, frame: nil)) == .ineligible
                          && reading(snapshot(subrole: kAXDialogSubrole, frame: nil)) == .ineligible,
                      "A window that didn't answer is told apart from one that isn't for tiling")
        /// A reply with everything but the subrole, which came back as `error`.
        func partial(_ error: AXError) -> AX.WindowSnapshot? {
            var error = error, origin = frame.origin, size = frame.size
            let reply: [CFTypeRef] = [kCFBooleanFalse, kCFBooleanFalse, AXValueCreate(.axError, &error)!,
                                      AXValueCreate(.cgPoint, &origin)!, AXValueCreate(.cgSize, &size)!, kCFNull]
            return AX.windowSnapshot(from: AX.parse(reply as CFArray, AX.windowSnapshotAttributes))
        }
        checks.expect(reading(partial(.cannotComplete)) == .unreadable && reading(partial(.noValue)) == .ineligible
                          && reading(partial(.attributeUnsupported)) == .ineligible,
                      "A subrole its app never answered for is unread; a window that has none is still left alone")
        // The same for every attribute that decides what the window is. The zoom button (last) is only asked for a join.
        let answers: [CFTypeRef] = {
            var origin = frame.origin, size = frame.size
            return [kCFBooleanFalse, kCFBooleanFalse, kAXStandardWindowSubrole as CFString,
                    AXValueCreate(.cgPoint, &origin)!, AXValueCreate(.cgSize, &size)!, kCFNull]
        }()
        func missing(_ indices: Set<Int>, fullScreen: Bool = false) -> AX.WindowSnapshot? {
            var error = AXError.cannotComplete
            var reply = answers
            if fullScreen { reply[1] = kCFBooleanTrue }
            for index in indices { reply[index] = AXValueCreate(.axError, &error)! }
            return AX.windowSnapshot(from: AX.parse(reply as CFArray, AX.windowSnapshotAttributes))
        }
        checks.expect(reading(missing([])) == .standard(frame) && (0..<5).allSatisfy { reading(missing([$0])) == .unreadable }
                          && reading(missing([5])) == .standard(frame) && reading(missing([0, 2], fullScreen: true)) == .ineligible,
                      "A window is unread when its app timed out on anything that decides whether to tile it")
        checks.expect(AX.canZoom(missing([]), timeout: 0.1) == true && AX.canZoom(missing([5]), timeout: 0.1) == nil,
                      "A zoom button its app never answered for doesn't count as one that isn't there")
        let here: [CGWindowID: CGRect] = [1: frame, 2: Fixture.rect(1000, 900), 3: CGRect(x: 0, y: 0, width: 40, height: 40)]
        checks.expect(WindowInspection.unreadFrames([.unreadable(1), .ineligible(2), .unreadable(3), .unreadable(9)], here: here) == [frame]
                          && WindowInspection.unreadFrames([.ineligible(1), .unreadable(nil), .unreadable(nil)], here: here) == [here[2]]
                          && WindowInspection.unreadFrames([.ineligible(1), .ineligible(2), .unreadable(nil)], here: here).isEmpty,
                      "Only unanswered windows on the display make a read incomplete")
    }

    // MARK: - 11

    @MainActor private static func undoCallsOffScanningTile(_ checks: CheckList) async {
        let windows = ClosePriorityFixture([("fixture.a", Fixture.rect(0, 1000)), ("fixture.b", Fixture.rect(2000, 900))],
                                           frontToBack: [0, 1])
        let scan = Gate()
        let fixture = Fixture(windows, visible: { _, _, _, retaining in
            scan.pass()
            return windows.visible(retaining: retaining)
        })
        defer { fixture.watchers.stop() }
        _ = await fixture.service.apply(Fixture.rect(1000, 1000), to: windows.windows[0], primaryHeight: 1000, crossingDisplays: false)
        scan.arm()
        let tile = Task { () -> CommandExecutor.Failure? in
            do {
                _ = try await fixture.executor.tile(.index(1), evenly: false, source: .automation)
                return nil
            } catch { return error as? CommandExecutor.Failure }
        }
        await scan.waitUntilHolding()
        let undo = Task { await fixture.undo() }
        await eventually { fixture.executor.tileScan?.calledOff == true }
        scan.release()
        _ = await undo.value
        let result = await tile.value?.result
        checks.expect(result?.message == "Tile undone" && result?.superseded == true && fixture.frame(0) == Fixture.rect(1000, 1000) && fixture.frame(1) == Fixture.rect(2000, 900),
                      "Undo calls off a Tile that is still reading windows and leaves the step before it")
        _ = await fixture.undo()
        checks.expect(fixture.frame(0) == Fixture.rect(0, 1000), "The next Undo takes the step before the Tile")
    }
}
