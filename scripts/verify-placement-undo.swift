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
        await supersededMoveIsReported(checks)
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

    /// Holds the writes of the window at `index` once armed, until released (or two seconds pass).
    private final class Gate: Sendable {
        private let armed = OSAllocatedUnfairLock(initialState: false)
        private let reached = OSAllocatedUnfairLock(initialState: false)
        private let semaphore = DispatchSemaphore(value: 0)
        var entered: Bool { reached.withLock { $0 } }
        func arm() { armed.withLock { $0 = true } }
        func pass() {
            guard armed.withLock({ let was = $0; $0 = false; return was }) else { return }
            reached.withLock { $0 = true }
            _ = semaphore.wait(timeout: .now() + 2)
        }
        func release() { semaphore.signal() }
        func waitUntilEntered() async {
            for _ in 0..<200 where !entered { try? await Task.sleep(for: .milliseconds(5)) }
        }
    }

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
        let first = Task { try await fixture.executor.undoLast() }
        await gate.waitUntilEntered()
        let second = Task { try await fixture.executor.undoLast() }
        let clock = ContinuousClock(), asked = clock.now
        _ = await service.frame(of: windows.windows[1])
        checks.expect(clock.now - asked < .milliseconds(500), "A slow app's Undo leaves the window service free to answer")
        try? await Task.sleep(for: .milliseconds(50))
        let held = fixture.frame(1).minX == 2000
        gate.release()
        let refused = [try? await first.value, try? await second.value].contains { $0 == nil }
        checks.expect(held && !refused && fixture.frame(0).minX == 0 && fixture.frame(1).minX == 1000,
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
        await gate.waitUntilEntered()
        let newer = Task { await move(2000) }
        try? await Task.sleep(for: .milliseconds(50))
        gate.release()
        let undone = await undo.value.restored
        _ = await newer.value
        // The fixture has no per-app lane for moves, so ask again for the frame the app would have ended on.
        _ = await move(2000)
        let again = await service.undoLast().restored
        checks.expect(undone && again && fixture.frame(0).minX == 0,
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
        try? await fixture.executor.undoLast()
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
        let here: [CGWindowID: CGRect] = [1: frame, 2: Fixture.rect(1000, 900), 3: CGRect(x: 0, y: 0, width: 40, height: 40)]
        checks.expect(WindowInspection.unreadFrames([.unreadable(1), .ineligible(2), .unreadable(3), .unreadable(9)], here: here) == [frame]
                          && WindowInspection.unreadFrames([.ineligible(1), .unreadable(nil), .unreadable(nil)], here: here) == [here[2]]
                          && WindowInspection.unreadFrames([.ineligible(1), .ineligible(2), .unreadable(nil)], here: here).isEmpty,
                      "Only unanswered windows on the display make a read incomplete")
    }

    // MARK: - 10

    @MainActor private static func supersededMoveIsReported(_ checks: CheckList) async {
        let windows = ClosePriorityFixture([("fixture.a", Fixture.rect(0, 1000))], frontToBack: [0])
        let fixture = Fixture(windows)
        defer { fixture.watchers.stop() }
        let first = Task { () -> String? in
            do {
                fixture.model.settings.snapSeconds = 0.4
                _ = try await fixture.executor.move(windows.windows[0], from: fixture.frame(0), to: Fixture.rect(500, 1000),
                                                    destination: fixture.display, source: .automation)
                return nil
            } catch { return (error as? CommandExecutor.Failure)?.message ?? "\(error)" }
        }
        for _ in 0..<200 where fixture.frame(0).minX == 0 { try? await Task.sleep(for: .milliseconds(5)) }
        // Straight to the service, so the first move loses its window rather than its display.
        _ = await fixture.service.apply(Fixture.rect(2000, 1000), to: windows.windows[0], primaryHeight: 1000, crossingDisplays: false)
        let message = await first.value
        checks.expect(message != nil && fixture.frame(0).minX == 2000, "A move a newer one took over is not reported as done")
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
        let tile = Task { () -> String? in
            do {
                _ = try await fixture.executor.tile(.index(1), evenly: false, source: .automation)
                return nil
            } catch { return (error as? CommandExecutor.Failure)?.message ?? "\(error)" }
        }
        await scan.waitUntilEntered()
        let undo = Task { try? await fixture.executor.undoLast() }
        try? await Task.sleep(for: .milliseconds(100))
        scan.release()
        _ = await undo.value
        let message = await tile.value
        checks.expect(message == "Tile undone" && fixture.frame(0) == Fixture.rect(1000, 1000) && fixture.frame(1) == Fixture.rect(2000, 900),
                      "Undo calls off a Tile that is still reading windows and leaves the step before it")
        try? await fixture.executor.undoLast()
        checks.expect(fixture.frame(0) == Fixture.rect(0, 1000), "The next Undo takes the step before the Tile")
    }
}
