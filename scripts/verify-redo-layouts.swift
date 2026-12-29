import AppKit
import os
import TesseraCore

/// Redo with named layouts and Restore My Desk: one step each way, and which of them counts as newer (PRO-202, PRO-203).
@MainActor
extension VerifyRedo {
    private typealias Desk = VerifyDeskRecorder.Desk
    private static let apps = [VerifyLayouts.browser, VerifyLayouts.editor, VerifyLayouts.chat, "fixture.notes", "fixture.mail"]

    static func layouts(_ checks: CheckList) async {
        await aLayoutIsOneStep(checks)
        await aLayoutFollowsUndosRules(checks)
        await aDeskIsOneStep(checks)
        await onlyALayoutThatMovesClearsIt(checks)
        await onlyADeskThatMovesClearsIt(checks)
        await aRedoneWindowIsTrustedAfterAWake(checks)
    }

    private static func apply(_ name: String, _ f: Fixture) async -> CommandResult {
        await f.executor.execute(.applyLayout(name: name), source: .menu)
    }

    /// Everything a layout changes: windows, tiled groups, the place and watch kept for a minimised window, and what learns.
    private struct Everything: Equatable {
        let frames: [CGRect]
        let groups: [[CGWindowID?]]
        let reserved: [[CGWindowID?]]
        let isWaiting: Bool
        let evenly: Set<SplitKey>
        let learned: [LearnedSplit]
    }

    /// The browser and editor are tiled evenly beside the place of a minimised chat window, and notes and mail are
    /// tiled on the second display. The layout swaps the browser and notes between the displays.
    private static func wide() async -> (f: Fixture, state: () -> Everything) {
        let places = [Fixture.rect(0, 1280), Fixture.rect(1280, 1280), Fixture.rect(2560, 1280),
                      Fixture.rect(3840, 1920), Fixture.rect(5760, 1920)]
        let windows = ClosePriorityFixture(Array(zip(apps, places)), frontToBack: [0, 1, 2, 3, 4])
        let f = Fixture(windows, secondDisplay: true, visible: { display, _, excluded, retaining in
            windows.visible(on: display, retaining: retaining).filter { !excluded.contains($0.window.bundleID ?? "") }
        })
        let watchers = f.watchers, chat = windows.windows[2], second = f.second!
        watchers.watch(windows.visible(on: f.display.frame, retaining: []), display: f.display)
        await watchers.reserveMembers([chat], on: f.key, minimised: true)
        windows.state.withLock { state in
            state.frontToBack.removeAll { $0 == chat }
            state.removed[chat.windowID!] = true
        }
        watchers.watch(windows.visible(on: f.display.frame, retaining: []), display: f.display)
        watchers.watch(windows.visible(on: second.frame, retaining: []), display: second)
        watchers.noLearn = [SplitKey(display: f.key, bundleIDs: [apps[0], apps[1]])]
        f.model.settings.learnedSplits = [LearnedSplit(key: SplitKey(display: f.key, bundleIDs: [apps[1], apps[3]]), slots: [], updated: .distantPast)]
        VerifyLayouts.add("Wide", [(apps[1], Fixture.rect(0, 1920)), (apps[3], Fixture.rect(1920, 1920)),
                                   (apps[0], Fixture.rect(3840, 1920)), (apps[4], Fixture.rect(5760, 1920))], to: f)
        let keys = [f.origin, watchers.workspaceKey(second.id.storageKey)]
        return (f, {
            let records = keys.map { watchers.workspaceStore[$0] }
            return Everything(frames: frames(f), groups: records.map { $0?.group.map(\.window.windowID) ?? [] },
                              reserved: records.map { $0?.reserved.map(\.window.windowID) ?? [] },
                              isWaiting: watchers.minimisedWindows.isWatching(chat), evenly: watchers.noLearn,
                              learned: f.model.settings.learnedSplits)
        })
    }

    private static func aLayoutIsOneStep(_ checks: CheckList) async {
        let (f, state) = await wide(), before = state()
        defer { f.watchers.stop() }
        checks.expect(before.isWaiting && before.reserved[0].count == 1 && before.groups.map(\.count) == [2, 2] && before.evenly.count == 1,
                      "The check has a tiled pair on each display, one with a minimised window's place beside it")
        _ = await apply("Wide", f)
        let applied = state()
        checks.expect(applied.frames[0] == Fixture.rect(3840, 1920) && applied.groups.map(\.count) == [2, 2] && applied.groups != before.groups
            && !applied.isWaiting && applied.evenly.isEmpty, "The layout moves windows between the displays and leaves a new pair on each")
        for time in ["", ", and a second time"] {
            let undone = await f.undo()
            checks.expect(undone && state() == before, "Undo takes the whole layout back\(time)")
            let redone = await redo(f)
            checks.expect(redone.ok && redone.message == nil && state() == applied,
                          "Redo puts every window, both groups and what they learn back as the layout left them\(time)")
        }
        try? await Task.sleep(for: .milliseconds(1200))
        checks.expect(state() == applied, "Automatic tiling leaves the redone layout alone")
        let first = await f.undo(), second = await f.undo()
        checks.expect(first && !second, "All of it was one step")
    }

    private static func aLayoutFollowsUndosRules(_ checks: CheckList) async {
        let (f, state) = await wide(), before = state().frames
        defer { f.watchers.stop() }
        _ = await apply("Wide", f)
        _ = await f.undo()
        f.model.settings.excludedBundleIDs = [apps[0]]
        let skipped = await redo(f)
        checks.expect(skipped.ok && frames(f) == [before[0], Fixture.rect(0, 1920), before[2], Fixture.rect(1920, 1920), before[4]],
                      "Redo leaves an app excluded since the layout alone and puts the others back")

        let (g, _) = await wide()
        defer { g.watchers.stop() }
        _ = await apply("Wide", g)
        _ = await g.undo()
        g.unplugSecond()
        let onOne = await redo(g)
        checks.expect(onOne.ok && g.display.frame.intersects(g.frame(0)) && g.frame(1) == Fixture.rect(0, 1920) && g.frame(3) == Fixture.rect(1920, 1920),
                      "With its display gone, Redo brings a layout's window within reach on the one that is left")
    }

    private static func aDeskIsOneStep(_ checks: CheckList) async {
        let desk = Desk(Fixture(VerifyLayouts.scrambled(), secondDisplay: true)), f = desk.fixture, home = frames(f)
        defer { desk.stop() }
        await desk.settle()
        VerifyDeskRecorder.mess(f)
        let messy = frames(f)
        _ = await desk.restore()
        let undone = await f.undo()
        checks.expect(undone && frames(f) == messy, "Undo takes a restored desk back")
        let redone = await redo(f)
        checks.expect(redone.ok && frames(f) == home, "Redo puts every window of the desk back")
        let again = await f.undo()
        checks.expect(again && frames(f) == messy, "And Undo takes it back again")
    }

    /// Three windows whose neighbours don't follow a snap. Every app refuses while `refusing` is set.
    private static func loose() -> (f: Fixture, refusing: OSAllocatedUnfairLock<Bool>) {
        let windows = VerifyLayouts.scrambled(), refusing = OSAllocatedUnfairLock(initialState: false)
        let f = Fixture(windows, write: { frame, window, crossing in
            refusing.withLock { $0 } ? false : windows.write(frame, window, crossing)
        })
        f.model.settings.splitRebalancesOnSnap = false
        return (f, refusing)
    }

    private static func snapAndUndo(_ f: Fixture) async {
        _ = await f.snap(1, to: Fixture.rect(0, 1000))
        _ = await f.undo()
    }

    private static func onlyALayoutThatMovesClearsIt(_ checks: CheckList) async {
        let (f, refusing) = loose()
        defer { f.watchers.stop() }
        let places = zip([apps[0], apps[1], apps[0]], frames(f)).map { ($0, $1) }
        VerifyLayouts.add("Here", places, to: f)
        VerifyLayouts.add("Elsewhere", [(apps[0], Fixture.rect(0, 1920))], to: f)
        await snapAndUndo(f)
        _ = await apply("Here", f)
        checks.expect(await f.executor.canRedo(), "A layout with everything in place keeps Redo")
        refusing.withLock { $0 = true }
        _ = await apply("Elsewhere", f)
        checks.expect(await f.executor.canRedo(), "So does one that every window refused")
        refusing.withLock { $0 = false }
        let moved = await apply("Elsewhere", f)
        let could = await f.executor.canRedo()
        checks.expect(moved.ok && !could, "A layout that moves a window clears it")
    }

    private static func onlyADeskThatMovesClearsIt(_ checks: CheckList) async {
        for moves in [false, true] {
            let (f, refusing) = loose(), desk = Desk(f)
            defer { desk.stop() }
            await desk.settle()
            desk.away.on = true
            await snapAndUndo(f)
            _ = await desk.restore()
            checks.expect(await f.executor.canRedo(), "A desk already in place keeps Redo")
            VerifySnapFollowing.set(f, 0, to: Fixture.rect(500, 900))
            refusing.withLock { $0 = !moves }
            _ = await desk.restore()
            let could = await f.executor.canRedo()
            if moves {
                checks.expect(!could && frames(f)[0] == Fixture.rect(2700, 900), "A desk that puts a window back clears it")
                continue
            }
            checks.expect(could && desk.position != nil, "One that every window refused keeps it, and Restore My Desk keeps its place")
            refusing.withLock { $0 = false }
            let redone = await redo(f)
            checks.expect(redone.ok && desk.position == nil, "Redo is a move like any other: the next Restore starts from the newest again")
        }
    }

    /// The Mac wakes, which moves windows about. Only where a command puts one counts after that.
    private static func aRedoneWindowIsTrustedAfterAWake(_ checks: CheckList) async {
        let (f, _) = loose(), desk = Desk(f)
        defer { desk.stop() }
        await desk.settle()
        let before = desk.history
        desk.away.on = true
        await snapAndUndo(f)
        desk.recorder.displaysChanged()
        desk.away.on = false
        desk.recorder.returned()
        await desk.settle()
        checks.expect(desk.history == before && !before.isEmpty, "A wake alone adds nothing for Restore My Desk")
        let redone = await redo(f)
        desk.recorder.activity()
        await desk.settle()
        let places = desk.history.first?.windows.compactMap { $0.place.frame(on: f.display) } ?? []
        checks.expect(redone.ok && desk.history.count == before.count + 1 && places.contains { WindowService.near($0, Fixture.rect(0, 1000)) },
                      "Where Redo puts a window is remembered, as for any Tessera command")
    }
}
