import AppKit
import os
import TesseraCore

/// Restore My Desk end to end: what `DeskRecorder` writes, and what the command puts back (PRO-203).
@MainActor
enum VerifyDeskRecorder {
    private typealias Fixture = ExecutorFixture
    private static let rect = Fixture.rect

    static func run() async throws {
        let checks = CheckList()
        await nothingRemembered(checks)
        await settlesThenRestores(checks)
        await unpluggingIsNotSaved(checks)
        await skipsWhatItIsNotSureOf(checks)
        await aMinimisedTwinIsNotIgnored(checks)
        await waitsWhileBusy(checks)
        await switchAndForget(checks)
        await quietWhenNothingChanges(checks)
        try checks.finish()
    }

    @MainActor private final class Flag { var on = false }

    /// A recorder whose waits pass at once and move its clock on by as much.
    @MainActor private final class Desk {
        let fixture: ExecutorFixture
        let recorder: DeskRecorder
        let file: URL
        private let clock: OSAllocatedUnfairLock<Date>
        /// A mouse button is down, the Mac is locked or Tessera is moving windows.
        let busy = Flag()
        var now: Date { clock.withLock { $0 } }

        init(_ fixture: ExecutorFixture, file: URL? = nil, session: String = "this start", busy: Bool = false) {
            self.busy.on = busy
            let flag = self.busy
            self.fixture = fixture
            let file = file ?? FileManager.default.temporaryDirectory.appending(path: "tessera-verify-desk-\(UUID().uuidString)/desks.json")
            self.file = file
            let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSinceReferenceDate: 900_000))
            self.clock = clock
            recorder = DeskRecorder(model: fixture.model, displays: fixture.displays, windows: fixture.service, file: file, session: session,
                                    surroundings: .init(isBusy: { flag.on }, now: { clock.withLock { $0 } }, sleep: { seconds in
                                        try Task.checkCancellation()
                                        clock.withLock { $0 += seconds }
                                    }))
        }

        var remembered: SavedDesk? { fixture.model.deskMemory.desk(for: DeskMemory.key(for: fixture.displays.displays)) }
        func restore(_ source: CommandSource = .menu) async -> CommandResult { await fixture.executor.execute(.restoreDesk, source: source) }
        /// Until no look is waiting or under way.
        func settle() async { await eventually { recorder.isIdle } }
        func stop() { recorder.stop(); fixture.watchers.stop() }
    }

    private static func frames(_ desk: Desk) -> [CGRect] { VerifyLayouts.frames(desk.fixture) }

    private static func mess(_ fixture: ExecutorFixture) {
        fixture.windows.state.withLock { state in
            for id in state.frames.keys { state.frames[id] = state.frames[id]!.insetBy(dx: 150, dy: 120).offsetBy(dx: 90, dy: 30) }
        }
    }

    private static func nothingRemembered(_ checks: CheckList) async {
        let fixture = Fixture(VerifyLayouts.scrambled()), before = VerifyLayouts.frames(fixture)
        defer { fixture.watchers.stop() }
        var result = await fixture.executor.execute(.restoreDesk, source: .menu)
        checks.expect(!result.ok && result.message == "Nothing to restore yet for these displays" && VerifyLayouts.frames(fixture) == before,
                      "With nothing remembered, it says so and moves nothing")
        fixture.model.settings.remembersDesk = false
        result = await fixture.executor.execute(.restoreDesk, source: .menu)
        checks.expect(!result.ok && result.message?.contains("isn’t remembering") == true, "With remembering off, it says that instead")
    }

    private static func settlesThenRestores(_ checks: CheckList) async {
        for paused in [false, true] {
            let desk = Desk(Fixture(VerifyLayouts.scrambled(), secondDisplay: true)), fixture = desk.fixture
            defer { desk.stop() }
            fixture.watchers.setPaused(paused)
            let home = frames(desk)
            await desk.settle()
            checks.expect(desk.remembered?.windows.count == 3, "An arrangement left alone is remembered")
            mess(fixture)
            let messy = frames(desk)
            let refused = await desk.restore(.automation)
            checks.expect(!refused.ok && frames(desk) == messy, "Automation can’t restore the desk, even with one remembered")
            let result = await desk.restore(.hotkey)
            checks.expect(result.ok && result.message == "3 windows back in place" && frames(desk) == home,
                          "\(paused ? "Paused: " : "")Restore My Desk puts every window back, two of one app included: \(result.message ?? "nothing")")
            checks.expect(await fixture.undo() && frames(desk) == messy, "One Undo takes it back")
            let mode = (try? FileManager.default.attributesOfItem(atPath: desk.file.path))?[.posixPermissions] as? Int
            checks.expect(mode == 0o600, "Only this account can read the file")
            let export = (try? JSONEncoder().encode(fixture.model.settings)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            checks.expect(!export.isEmpty && !export.contains(VerifyLayouts.browser), "Exported settings hold nothing about the desk")
        }
    }

    private static func unpluggingIsNotSaved(_ checks: CheckList) async {
        let windows = ClosePriorityFixture([(VerifyLayouts.browser, rect(4000, 900)), (VerifyLayouts.editor, rect(100, 1500))], frontToBack: [0, 1])
        let desk = Desk(Fixture(windows, secondDisplay: true)), fixture = desk.fixture, home = frames(desk)
        defer { desk.stop() }
        await desk.settle()
        let both = desk.remembered
        // macOS moves the second display's window when it goes, and back somewhere else when it returns.
        fixture.unplugSecond()
        let shoved = CoordinateSpace.toAX(rect(1000, 900), primaryHeight: 1000)
        windows.state.withLock { $0.frames[windows.windows[0].windowID!] = shoved }
        desk.recorder.displaysChanged()
        await desk.settle()
        checks.expect(desk.remembered == nil, "Where macOS left the windows after an unplug isn’t taken for a settled desk")
        fixture.replugSecond()
        desk.recorder.displaysChanged()
        await desk.settle()
        checks.expect(desk.remembered == both && both != nil, "Plugging back in doesn’t replace what was remembered for both displays")
        let result = await desk.restore()
        checks.expect(result.ok && frames(desk) == home, "Restore My Desk then puts the window back on its display: \(result.message ?? "nothing")")
    }

    private static func skipsWhatItIsNotSureOf(_ checks: CheckList) async {
        let first = Desk(Fixture(VerifyLayouts.scrambled())), home = frames(first)
        await first.settle()
        first.stop()
        // After a restart the window numbers mean nothing. One browser window came back, so which one is it?
        let windows = ClosePriorityFixture([(VerifyLayouts.browser, rect(500, 900)), (VerifyLayouts.editor, rect(1800, 1500))], frontToBack: [0, 1])
        let desk = Desk(Fixture(windows), file: first.file, session: "after a restart")
        defer { desk.stop() }
        checks.expect(desk.fixture.model.deskMemory.desks.first?.windows.allSatisfy { $0.identity == nil } == true, "A restart drops the window numbers")
        let result = await desk.restore()
        checks.expect(result.ok && desk.fixture.frame(1) == home[1], "After a restart, an app’s only window goes back")
        checks.expect(desk.fixture.frame(0) == rect(500, 900) && result.message?.contains("skipped") == true,
                      "One window for two places is left alone, and says so: \(result.message ?? "nothing")")
    }

    private static func aMinimisedTwinIsNotIgnored(_ checks: CheckList) async {
        let apps = [(VerifyLayouts.browser, rect(0, 900)), (VerifyLayouts.editor, rect(1800, 1500))]
        let first = Desk(Fixture(ClosePriorityFixture(apps, frontToBack: [0, 1])))
        await first.settle()
        first.stop()
        let desk = Desk(Fixture(ClosePriorityFixture(apps, frontToBack: [0, 1])), file: first.file, session: "after a restart")
        defer { desk.stop() }
        mess(desk.fixture)
        let messy = frames(desk)
        let twin = desk.fixture.windows.windows[0].pid
        desk.fixture.minimisedApps.withLock { $0 = [twin] }
        let result = await desk.restore()
        checks.expect(desk.fixture.frame(0) == messy[0] && result.message?.contains("can’t tell fixture.browser’s windows apart") == true,
                      "An app’s only open window isn’t taken for the remembered one while another is minimised: \(result.message ?? "nothing")")
        checks.expect(desk.fixture.frame(1) == rect(1800, 1500), "The app with one window still goes back")
    }

    private static func waitsWhileBusy(_ checks: CheckList) async {
        let desk = Desk(Fixture(VerifyLayouts.scrambled()), busy: true), start = desk.now
        defer { desk.stop() }
        await eventually { desk.now.timeIntervalSince(start) > 3 * DeskTracker.settleTime }
        checks.expect(desk.remembered == nil && desk.now > start, "Nothing is remembered while a mouse button is down or Tessera is moving windows")
        desk.busy.on = false
        await desk.settle()
        checks.expect(desk.remembered?.windows.count == 3, "It is once that is over")
    }

    private static func switchAndForget(_ checks: CheckList) async {
        let desk = Desk(Fixture(VerifyLayouts.scrambled())), model = desk.fixture.model
        defer { desk.stop() }
        await desk.settle()
        let kept = desk.remembered
        model.settings.remembersDesk = false
        desk.recorder.settingsChanged()
        mess(desk.fixture)
        desk.recorder.activity()
        await desk.settle()
        checks.expect(kept != nil && desk.remembered == kept, "Turned off, nothing new is remembered")
        model.forgetDesks?()
        let stored = (try? Data(contentsOf: desk.file)).map { String(decoding: $0, as: UTF8.self) }
        checks.expect(model.deskMemory.desks.isEmpty && stored?.contains(VerifyLayouts.browser) == false, "Forgetting empties the file too")
    }

    private static func quietWhenNothingChanges(_ checks: CheckList) async {
        let reads = OSAllocatedUnfairLock(initialState: 0), windows = VerifyLayouts.scrambled()
        let desk = Desk(Fixture(windows, visible: { _, _, _, retaining in reads.withLock { $0 += 1 }; return windows.visible(retaining: retaining) }))
        defer { desk.stop() }
        await desk.settle()
        let before = reads.withLock { $0 }
        for _ in 0..<5 {
            desk.recorder.activity()
            await desk.settle()
        }
        checks.expect(before > 0 && reads.withLock { $0 } == before, "While no window has moved, apps aren’t asked again")
    }
}
