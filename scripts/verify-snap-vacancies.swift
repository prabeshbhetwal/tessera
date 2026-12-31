import AppKit
import TesseraCore

extension VerifySnapPreview {
    static func verifyVacancies(_ checks: CheckList) async {
        await reservedSource(checks)
        await reservedDestination(checks)
        await blockedSource(checks)
        await fullDestination(checks)
        await constrainedSource(checks)
        await changedBeforeWrite(checks)
        await verifySnapSettlement(checks)
    }

    static func twoDisplays(_ frames: [CGRect], layout: GroupLayoutSettings? = nil,
                                    write: ExecutorFixture.Write? = nil) -> ExecutorFixture {
        let windows = fixture(frames)
        return ExecutorFixture(windows, secondDisplay: true, layout: layout, write: write,
                               visible: { display, _, _, retained in windows.visible(on: display, retaining: retained) })
    }

    static func reserve(_ f: ExecutorFixture, _ index: Int, on display: DisplayContext) {
        let held = f.windows.windows[index]
        f.windows.remove(index, minimised: true)
        let key = f.watchers.workspaceKey(display.id.storageKey)
        let members = f.windows.visible(on: display.frame, retaining: f.windows.windows).filter { $0.window != f.windows.windows[0] }
        let group = display == f.display ? [(window: f.windows.windows[0], frame: f.frame(0))] + members : members
        f.watchers.watch(group, display: display)
        f.watchers.workspaceStore.reserve([(held, f.frame(index))], at: key)
        f.watchers.trackMinimised(held, others: group.map(\.window), displayKey: key.display, rejoin: false)
    }

    private static func reservedSource(_ checks: CheckList) async {
        let rect = ExecutorFixture.rect
        let before = [rect(1920, 960), rect(0, 960), rect(960, 960), rect(2880, 960)]
        let f = twoDisplays(before)
        defer { f.watchers.stop() }
        reserve(f, 2, on: f.display)
        func holds(_ indices: [Int]) -> Bool {
            let record = f.watchers.workspaceStore[f.origin]
            return record?.reserved.map(\.frame) == [before[2]] && record?.restores.map(\.window) == [f.windows.windows[2]]
                && record?.group.count == indices.count
                && indices.allSatisfy { i in record?.group.contains { $0.window == f.windows.windows[i] && $0.frame == f.frame(i) } == true }
        }
        let goal = rect(3840, 1920)
        let outline = preview(f, await read(f), goal)
        let written = await snap(f, to: goal)
        checks.expect(holds([1, 3]) && f.frame(0) == goal && written == [rect(1920, 1920)] && same(outline, written),
                      "A snap fills the third quarter and leaves the reserved second quarter alone",
                      seen: ["outline \(outline), written \(written)"])
        let undone = await f.undo()
        checks.expect(undone && holds([0, 1, 3]) && before.indices.map(f.frame) == before,
                      "Undo restores both the source cohort and its reservation")
        do { _ = try await f.executor.redoLast() } catch { return checks.expect(false, "The reserved snap can be redone") }
        checks.expect(holds([1, 3]) && f.frame(3) == rect(1920, 1920), "Redo also keeps the source reservation")
    }

    private static func reservedDestination(_ checks: CheckList) async {
        let rect = ExecutorFixture.rect
        let before = [rect(0, 1920), rect(3840, 960), rect(4800, 960), rect(5760, 960), rect(6720, 960)]
        let f = twoDisplays(before)
        defer { f.watchers.stop() }
        let destination = f.second!
        reserve(f, 2, on: destination)
        let context = await read(f)
        let outline = preview(f, context, before[1])
        let written = await snap(f, to: before[1])
        let record = f.watchers.workspaceStore[f.watchers.workspaceKey(destination.id.storageKey)]
        let clear = !written.contains { overlapsWindow($0, before[2]) }
        checks.expect(f.frame(0) == before[1] && clear && same(outline, written) && record?.reserved.map(\.frame) == [before[2]],
                      "An explicit target cannot send followers into a reserved destination tile",
                      seen: ["outline \(outline), written \(written)"])
    }

    private static func blockedSource(_ checks: CheckList) async {
        let rect = ExecutorFixture.rect
        let before = [rect(960, 960), rect(0, 960), rect(1920, 960), rect(2880, 960),
                      CGRect(x: 1100, y: 100, width: 800, height: 600)]
        let f = twoDisplays(before)
        defer { f.watchers.stop() }
        f.watchers.watch(f.windows.visible(on: f.display.frame, retaining: []), display: f.display)
        f.windows.state.withLock { $0.frontToBack = [1, 4, 0, 2, 3].map { f.windows.windows[$0] } }
        let goal = rect(3840, 1920)
        let outline = preview(f, await read(f), goal)
        let written = await snap(f, to: goal)
        let record = f.watchers.workspaceStore[f.origin]
        checks.expect(f.frame(0) == goal && outline.isEmpty && written.isEmpty && record?.group.count == 3,
                      "A panel above the source vacancy keeps the requested snap but stops automatic followers")
    }

    private static func fullDestination(_ checks: CheckList) async {
        let rect = ExecutorFixture.rect
        let before = [rect(0, 1920), rect(1920, 1920), rect(3840, 1920), rect(5760, 1920)]
        let layout = GroupLayoutSettings(preference: .sideBySide, minimumTileWidth: 1100)
        let f = twoDisplays(before, layout: layout)
        defer { f.watchers.stop() }
        f.watchers.watch(f.windows.visible(on: f.display.frame, retaining: []), display: f.display)
        let goal = rect(3840, 1920)
        let outline = preview(f, await read(f), goal)
        let written = await snap(f, to: goal)
        checks.expect(f.frame(0) == goal && outline == [wide] && written == outline,
                      "When destination neighbours cannot fit, the source can still fill its vacancy")
        checks.expect(await f.undo() && before.indices.map(f.frame) == before, "Undo takes back just the snap and the source repair")
    }

    private static func constrainedSource(_ checks: CheckList) async {
        let rect = ExecutorFixture.rect
        let before = [rect(960, 960), rect(0, 960), rect(1920, 960), rect(2880, 960)]
        let windows = fixture(before)
        let f = ExecutorFixture(windows, secondDisplay: true, write: { frame, window, crossing in
            var actual = frame
            if window == windows.windows[2] { actual.size.width = min(960, frame.width) }
            return windows.write(actual, window, crossing)
        }, visible: { display, _, _, retained in windows.visible(on: display, retaining: retained) })
        defer { f.watchers.stop() }
        f.watchers.watch(windows.visible(), display: f.display)
        let goal = CGRect(x: 3840, y: 0, width: 1920, height: 800)
        let moved = await snap(f, to: goal)
        let record = f.watchers.workspaceStore[f.origin]
        checks.expect(moved.isEmpty && f.frame(0) == goal && record?.group.count == 3,
                      "A short landing on the source rolls peers back while keeping the target on the other display",
                      seen: ["moved \(moved)"])
        checks.expect(await f.undo() && before.indices.map(f.frame) == before && f.watchers.workspaceStore[f.origin]?.group.count == 4,
                      "Undo of the constrained cross-display snap restores the original group")
    }

    private static func changedBeforeWrite(_ checks: CheckList) async {
        let rect = ExecutorFixture.rect
        let before = [rect(1920, 960), rect(0, 960), rect(960, 960), rect(2880, 960)]
        let windows = fixture(before)
        let f = ExecutorFixture(windows, secondDisplay: true, visible: { display, _, _, retained in
            let observed = windows.visible(on: display, retaining: retained)
            if display.minX == 0 && !retained.isEmpty {
                windows.state.withLock { $0.frames[windows.windows[3].windowID!]?.size.width = 810 }
            }
            return observed
        })
        defer { f.watchers.stop() }
        reserve(f, 2, on: f.display)
        let goal = rect(3840, 1920)
        _ = await snap(f, to: goal)
        let record = f.watchers.workspaceStore[f.origin]
        checks.expect(f.frame(0) == goal && f.frame(3).width == 810
                      && record?.reserved.map(\.frame) == [before[2]] && record?.group.count == 2
                      && record?.group.contains { $0.window == windows.windows[3] && $0.frame.width == 810 } == true,
                      "A source peer moving just before the snap keeps its own position and the neighbouring reservation")
        checks.expect(await f.undo() && f.frame(0) == before[0] && f.frame(3).width == 810
                      && f.watchers.workspaceStore[f.origin]?.reserved.map(\.frame) == [before[2]],
                      "Undo of the target-only fallback keeps the independent movement and reserved tile")
    }
}
