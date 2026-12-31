import AppKit
import TesseraCore

extension VerifyObstructedClose {
    private static func reserveMiddle(in row: Row) -> CGRect {
        let held = row.fixture.windows[1]
        let frame = row.fixture.read(held)!
        row.fixture.remove(1, minimised: true)
        row.watchers.workspaceStore.reserve([(held, frame)], at: row.origin)
        row.watchers.watch(row.fixture.visible(), display: row.display)
        return frame
    }

    static func verifyReservedTiles(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        let reserved = reserveMiddle(in: row)
        row.watchers.model.settings.splitTilesNewWindow = true
        let members = row.fixture.visible().map(\.window)
        let group = [row.key: members]
        row.panel(inFront: true)
        let opening = row.fixture.windows[4]
        let request = SplitWatchers.JoinRequest(
            pid: opening.pid, trigger: "created", origin: row.watchers.windows.mutationContext.capture(),
            known: group, groups: group, startsGroups: true, restored: false, existing: [],
            restoringMinimised: false, freshApp: true)
        let (result, reason) = await row.watchers.join(request)
        let visible = row.fixture.visible()
        checks.expect(result == .tiled && visible.count == 4 && !visible.contains { overlapsWindow($0.frame, reserved) }
                      && row.watchers.workspaceStore[row.origin]?.reserved.map(\.frame) == [reserved]
                      && LearnedSplit.coverage(of: visible.map(\.frame) + [reserved], in: Row.usable, gap: 0) > 0.999,
                      "A new app can share the space beside a reserved quarter without using the reserved slot",
                      seen: [reason, "\(visible.map(\.frame))"])
        await reservedHandLearning(checks)
        await quitDuringReservation(checks)
        await oversizedFill(checks)
        await rightColumnJoin(checks)
        await gappedHistory(checks)
    }

    private static func rightColumnJoin(_ checks: CheckList) async {
        let usable = CGRect(x: 0, y: 0, width: 1600, height: 1250)
        let held = CGRect(x: 0, y: 0, width: 800, height: 1250)
        let right = CGRect(x: 800, y: 0, width: 800, height: 625)
        for policy in [SplitJoinOverflowAction.keepIntact, .arrangeInGrid] {
            let windows = VerifySnapPreview.fixture([held, right, right.offsetBy(dx: 0, dy: 625), right], usable: usable)
            let f = ExecutorFixture(windows)
            defer { f.watchers.stop() }
            f.model.settings.splitTilesNewWindow = true
            f.model.settings.splitJoinOverflowAction = policy
            windows.remove(0, minimised: true)
            let peers = [1, 2].map { (window: windows.windows[$0], frame: f.frame($0)) }
            f.watchers.watch(peers, display: f.display)
            f.watchers.workspaceStore.reserve([(windows.windows[0], held)], at: f.origin)
            let group = [f.key: peers.map(\.window)]
            let opening = windows.windows[3]
            windows.state.withLock { $0.frontToBack = [opening] + peers.map(\.window) }
            let request = SplitWatchers.JoinRequest(pid: opening.pid, trigger: "created",
                origin: f.service.mutationContext.capture(), known: group, groups: group, startsGroups: true,
                restored: false, existing: [], restoringMinimised: false, freshApp: true)
            let (result, reason) = await f.watchers.join(request)
            let frames = [1, 2, 3].map(f.frame)
            if policy == .keepIntact {
                checks.expect(windows.state.withLock { $0.writes.isEmpty },
                              "Keep the group intact never adds a row beside a reservation")
            } else {
                checks.expect(result == .tiled && GroupTiling.keepsClear(frames, of: [held])
                              && LearnedSplit.coverage(of: frames + [held], in: usable, gap: 0) > 0.999,
                              "Grid overflow can fit a third row beside a reserved half", seen: [reason, "\(frames)"])
            }
        }
    }

    private static func gappedHistory(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        let second = row.fixture.windows[1]
        row.fixture.state.withLock { $0.frames[second.windowID!] = CGRect(x: 1200, y: 0, width: 720, height: 1050) }
        let before = row.fixture.visible()
        let survivors = before.filter { $0.window != second }
        let slots = survivors.map { Slot(bundleID: $0.window.bundleID!, rect: UnitRect($0.frame, in: Row.usable)) }
        let split = LearnedSplit(key: SplitKey(survivors, on: row.display), slots: slots, updated: .now)
        row.watchers.model.settings.learnedSplits = [split]
        row.watchers.watch(before, display: row.display)
        row.close()
        await row.settle()
        let frames = row.fixture.visible().map(\.frame).sorted { $0.minX < $1.minX }
        checks.expect(frames[0].maxX == 960 && frames[1].minX == 1200 && frames[1].maxX == 2880,
                      "An earlier inset can stay without turning a newly vacated tile into another gap",
                      seen: ["\(frames)"])
    }

    private static func oversizedFill(_ checks: CheckList) async {
        let row = Row(write: { fixture, frame, window, crossing in
            var actual = frame
            if frame.width > 960 { actual.size.width += 180 }
            return fixture.write(actual, window, crossing)
        })
        defer { row.watchers.stop() }
        row.watchers.model.settings.splitOnMinimise = .leaveSpace
        let held = row.fixture.windows[2]
        row.fixture.remove(2, minimised: true)
        row.watchers.workspaceStore.reserve([(held, row.fixture.read(held)!)], at: row.origin)
        row.watchers.watch(row.fixture.visible(), display: row.display)
        row.close()
        await row.settle()
        checks.expect(row.fixture.read(row.fixture.windows[0])?.width == 960
                      && row.watchers.workspaceStore[row.origin]?.reserved.map(\.window) == [held]
                      && row.watchers.workspaceStore[row.origin]?.recoveryPending == true,
                      "A close repair that spills into a reserved neighbour rolls back and can retry")
    }

    private static func quitDuringReservation(_ checks: CheckList) async {
        var probe = SplitWatchers.ProcessProbe.live
        var reads = 0
        probe.isRunning = { _ in reads += 1; return reads == 1 }
        let row = Row(probe: probe)
        defer { row.watchers.stop() }
        row.watchers.model.settings.splitOnCloseKeepsRunning = .leaveSpace
        row.close()
        await row.settle()
        checks.expect(reads > 1 && row.filled && row.watchers.workspaceStore[row.origin]?.reserved.isEmpty == true,
                      "An app that quits during a leave-space check releases the slot")
    }

    private static func reservedHandLearning(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        _ = reserveMiddle(in: row)
        let prior = VerifyClosePriority.split(["tile.0", "tile.2", "tile.3"], widths: [1280, 1280, 1280],
                                               updated: 2, display: row.key)
        row.watchers.model.settings.learnedSplits = [prior]
        let hand = row.fixture.windows[2]
        row.fixture.state.withLock {
            $0.frames[hand.windowID!]?.size.width = 910
            $0.frames[row.fixture.windows[3].windowID!] = CGRect(x: 2830, y: 0, width: 1010, height: 1050)
        }
        guard let watcher = row.watchers.watchers[row.key] else { return checks.expect(false, "Watch still armed") }
        _ = watcher.save(row.fixture.visible(), display: row.display, onlyIfChanged: true, resizedByHand: hand)
        checks.expect(row.watchers.model.settings.learnedSplits == [prior],
                      "Resizing beside a temporary reservation keeps the full three-window split")
        let explicit = row.watchers.save(row.fixture.visible(), display: row.display)
        let saved = try? explicit.get()
        checks.expect(saved?.changed == true && row.watchers.model.settings.learnedSplits.first?.pinned == true,
                      "Remember Split can still save a deliberate gap")
    }
}
