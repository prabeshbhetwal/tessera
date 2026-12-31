import AppKit
import TesseraCore

extension VerifySnapPreview {
    static func verifySnapSettlement(_ checks: CheckList) async {
        await roundedTarget(checks, oversized: false)
        await roundedTarget(checks, oversized: true)
        await takingReservedTile(checks)
        await narrowNeighbour(checks)
        await occupiedDestination(checks)
        await peerLeavesBeforeSnap(checks)
        await independentSettlement(checks)
        await unreadDestination(checks)
        await grabbedBackDuringPreflight(checks)
    }

    private static func roundedTarget(_ checks: CheckList, oversized: Bool) async {
        let rect = ExecutorFixture.rect
        let before = [rect(0, 1920), rect(1920, 1920)] + (oversized ? [rect(3840, 3840)] : [])
        let windows = fixture(before)
        let f = ExecutorFixture(windows, secondDisplay: true, write: { frame, window, crossing in
            var actual = frame
            if window == windows.windows[0], frame.minX >= 3840 {
                if oversized { actual.size.width += 128 } else { actual.size.height -= 8 }
            }
            return windows.write(actual, window, crossing)
        }, visible: { display, _, _, retained in windows.visible(on: display, retaining: retained) })
        defer { f.watchers.stop() }
        f.watchers.watch(windows.visible(on: f.display.frame, retaining: []), display: f.display)
        let goal = rect(3840, 1920)
        let outline = preview(f, await read(f), goal)
        let moved = await snap(f, to: goal)
        if oversized {
            checks.expect(f.frame(0).width > goal.width && moved.isEmpty,
                          "An oversized target that intrudes into a follower still rolls the followers back")
        } else {
            checks.expect(f.frame(0).height == 992 && moved == [wide] && outline == moved,
                          "An app rounding its height down on the second display leaves the source repair in place",
                          seen: ["outline \(outline), moved \(moved), landed \(f.frame(0))"])
        }
        checks.expect(await f.undo() && before.indices.map(f.frame) == before,
                      "Undo restores both displays after a constrained target lands")
    }

    private static func takingReservedTile(_ checks: CheckList) async {
        let rect = ExecutorFixture.rect
        let before = [rect(0, 1920), rect(3840, 960), rect(4800, 960), rect(5760, 960), rect(6720, 960)]
        let f = twoDisplays(before)
        defer { f.watchers.stop() }
        let display = f.second!, key = f.watchers.workspaceKey(display.id.storageKey)
        reserve(f, 2, on: display)
        let held = f.windows.windows[2]
        func reserved() -> Bool {
            let record = f.watchers.workspaceStore[key]
            return record?.reserved.map(\.window) == [held] && record?.restores.map(\.window) == [held]
                && f.watchers.minimisedWindows.isWatching(held)
        }
        func replaced() -> Bool {
            let record = f.watchers.workspaceStore[key]
            return record?.reserved.isEmpty == true && record?.restores.isEmpty == true
                && !f.watchers.minimisedWindows.isWatching(held) && f.frame(0) == before[2]
                && record?.group.contains { $0.window == f.windows.windows[0] && $0.frame == before[2] } == true
        }
        _ = await snap(f, to: before[2])
        checks.expect(replaced(), "An explicit snap into a reserved slot never leaves two owners of the same tile")
        checks.expect(await f.undo() && reserved() && f.frame(0) == before[0],
                      "Undo restores the reserved slot and its restore observation")
        do { _ = try await f.executor.redoLast() }
        catch { return checks.expect(false, "The snap into a reservation can be redone") }
        checks.expect(replaced(), "Redo releases the occupied reservation again")
    }

    private static func narrowNeighbour(_ checks: CheckList) async {
        let rect = ExecutorFixture.rect
        let before = [rect(0, 1920), rect(1920, 1920), rect(3840, 500), rect(4800, 960), rect(5760, 1920)]
        let layout = GroupLayoutSettings(preference: .sideBySide, minimumTileWidth: 640)
        let f = twoDisplays(before, layout: layout)
        defer { f.watchers.stop() }
        f.watchers.watch(f.windows.visible(on: f.display.frame, retaining: []), display: f.display)
        reserve(f, 3, on: f.second!)
        let goal = rect(4340, 460)
        let outline = preview(f, await read(f), goal)
        let moved = await snap(f, to: goal)
        checks.expect(f.frame(0) == goal && f.frame(2) == before[2] && moved == [wide] && outline == moved,
                      "An untouched narrow tile on the destination does not veto the source repair or its preview",
                      seen: ["outline \(outline), moved \(moved), landed \(f.frame(0))"])
    }

    private static func occupiedDestination(_ checks: CheckList) async {
        let rect = ExecutorFixture.rect
        let before = [rect(0, 1920), rect(1920, 1920), rect(3840, 1920), rect(5760, 1920)]
        let f = twoDisplays(before, layout: GroupLayoutSettings(preference: .sideBySide, minimumTileWidth: 1100))
        defer { f.watchers.stop() }
        let destination = f.second!, key = f.watchers.workspaceKey(destination.id.storageKey)
        for display in [f.display, destination] {
            f.watchers.watch(f.windows.visible(on: display.frame, retaining: []), display: display)
        }
        _ = await snap(f, to: before[2])
        checks.expect(f.frame(0) == before[2] && f.frame(1) == wide && f.watchers.workspaceStore[key]?.group.isEmpty != false,
                      "A destination that cannot make room gives up the tiles covered by a manual snap")
        checks.expect(await f.undo() && f.watchers.workspaceStore[key]?.group.count == 2 && before.indices.map(f.frame) == before,
                      "Undo restores the covered destination group along with the source group")
    }

    private static func peerLeavesBeforeSnap(_ checks: CheckList) async {
        let rect = ExecutorFixture.rect
        let before = [rect(1920, 960), rect(0, 960), rect(960, 960), rect(2880, 960)]
        let windows = fixture(before), away = rect(6240, 960)
        let f = ExecutorFixture(windows, secondDisplay: true, visible: { display, _, _, retained in
            let observed = windows.visible(on: display, retaining: retained)
            if display.minX == 0 && !retained.isEmpty {
                windows.state.withLock { $0.frames[windows.windows[3].windowID!] = away }
            }
            return observed
        })
        defer { f.watchers.stop() }
        reserve(f, 2, on: f.display)
        _ = await snap(f, to: rect(3840, 1920))
        func holdsPeer() -> Bool {
            f.watchers.workspaceStore[f.origin]?.group.contains { $0.window == windows.windows[3] } == true
        }
        checks.expect(f.frame(3) == away && !holdsPeer(), "A peer that left during preflight is no longer watched on the source")
        checks.expect(await f.undo() && !holdsPeer() && f.frame(3) == away,
                      "Undo does not reclaim a peer that independently left the source")
    }

    private static func independentSettlement(_ checks: CheckList) async {
        let rect = ExecutorFixture.rect
        let f = twoDisplays([rect(0, 1920), rect(1920, 1920)])
        defer { f.watchers.stop() }
        let group = f.windows.visible()
        f.watchers.watch(group, display: f.display)
        let destination = f.second!, context = f.service.mutationContext
        let ticket = context.capture()
        let sourceBefore = f.watchers.snapshotWorkspace(f.key, ticket: ticket)
        let before = f.watchers.snapshotWorkspace(destination.id.storageKey, ticket: ticket)
        let source = SnapSource(display: f.display, survivors: [group[1]], reserved: [], goals: [])
        let goal = rect(3840, 1920)
        _ = f.windows.write(goal, group[0].window, true)
        context.supersedeLayouts(on: [destination.id.storageKey])
        let result = GroupMoveResult(landed: [goal], undoMarker: nil, outcome: .landed, usedFallback: false)
        _ = await WindowMutationScope.$ticket.withValue(ticket) {
            await f.executor.settleBalancedSnap(result, group: [group[0]], display: destination, before: before,
                                               watchedBundles: [], source: source, sourceBefore: sourceBefore)
        }
        checks.expect(f.watchers.workspaceStore[f.origin]?.group.map(\.window) == [group[1].window]
                      && f.watchers.workspaceStore[before.key] == nil,
                      "A newer command on the destination still lets the snap settle its own source display")
    }

    private static func unreadDestination(_ checks: CheckList) async {
        let rect = ExecutorFixture.rect
        let before = [rect(0, 1920), rect(1920, 1920), rect(3840, 1920), rect(5760, 1920)]
        let windows = fixture(before)
        let f = ExecutorFixture(windows, secondDisplay: true, read: { window in
            window == windows.windows[3] ? nil : windows.read(window)
        }, visible: { display, _, _, retained in windows.visible(on: display, retaining: retained) })
        defer { f.watchers.stop() }
        for display in [f.display, f.second!] {
            f.watchers.watch(windows.visible(on: display.frame, retaining: []), display: display)
        }
        let moved = await snap(f, to: before[2])
        checks.expect(f.frame(0) == before[2] && f.frame(2) == before[2] && f.frame(3) == before[3] && moved == [wide],
                      "A destination peer that cannot be read keeps its tile free of automatic followers",
                      seen: ["changed \(moved), original neighbour \(f.frame(2))"])
    }

    /// The person picks up their window again between inspecting the source and claiming the move.
    private static func grabbedBackDuringPreflight(_ checks: CheckList) async {
        let rect = ExecutorFixture.rect
        let before = [rect(0, 1920), rect(1920, 1920)]
        let windows = fixture(before)
        let target = windows.windows[0], byHand = rect(700, 1450)
        let f = ExecutorFixture(windows, secondDisplay: true, visible: { display, _, _, retained in
            let observed = windows.visible(on: display, retaining: retained)
            if display.minX == 0 && !retained.isEmpty {
                windows.state.withLock { $0.frames[target.windowID!] = byHand }
            }
            return observed
        })
        defer { f.watchers.stop() }
        f.watchers.watch(windows.visible(), display: f.display)
        let drag = HandDrag(window: target, before: before[0], now: before[0])
        let outcome = await WindowMutationScope.$handDrag.withValue(drag) {
            await f.executor.place(target, current: before[0], goal: rect(3840, 1920))
        }
        checks.expect(outcome == .superseded && f.frame(0) == byHand && windows.state.withLock { $0.writes.isEmpty },
                      "A target-only fallback never pulls a window back out of the user's hand",
                      seen: ["result \(outcome), landed \(f.frame(0))"])
    }
}
