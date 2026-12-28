import AppKit
import os
import TesseraCore

/// A close whose space can't be filled lets go: the windows left are watched where they stand and nothing fires late.
@MainActor
enum VerifyBlockedRecovery {
    static func run() async throws {
        let checks = CheckList()
        await dropsAfterAMove(checks)
        await dropsOutOfRetries(checks)
        await dropsForAnExcludedApp(checks)
        await dropsForAWindowOnAnotherDisplay(checks)
        await waitsForUnreadWindows(checks)
        try checks.finish()
    }

    /// Three windows side by side; the middle one (index 1) is the one that goes.
    private struct Setup {
        let fixture = ClosePriorityFixture([
            ("browser", VerifyClosePriority.rect(0, 1200)), ("closing", VerifyClosePriority.rect(1200, 1440)),
            ("workbench", VerifyClosePriority.rect(2640, 1200))
        ], frontToBack: [2, 1, 0])
        let model: SettingsModel
        let unread = OSAllocatedUnfairLock(initialState: [CGRect]())
        let watchers: SplitWatchers
        let display: DisplayContext

        @MainActor init() {
            let model = SettingsModel()
            model.settings.snapSeconds = 0
            self.model = model
            let display = DisplayContext(
                id: DisplayID(vendor: 71, model: 72, serial: 73, uuid: nil), visibleFrame: ClosePriorityFixture.usable,
                range: ColumnRange(minCols: 2, maxCols: 6, defaultCols: 5, maxRows: 2, isPortrait: false),
                profile: DisplayProfile(columns: 5, gap: 0, padding: 0))
            let key = display.id.storageKey
            let context = WindowMutationContext(topology: {
                WindowTopology(primary: 1, displays: [.init(number: 1, key: key, bounds: display.frame)])
            }, workspaces: { [key: 1] })
            let service = WindowService(
                readFrame: fixture.read, writeFrame: fixture.write,
                visibleWindows: { [fixture] _, _, excluding, retaining in
                    fixture.visible(retaining: retaining).filter { !excluding.contains($0.window.bundleID ?? "") }
                }, removalKind: fixture.removal, unreadWindows: { [unread] in unread.withLock { $0 } }, mutationContext: context)
            watchers = SplitWatchers(windows: service, displays: DisplayService(settings: { model.settings }, displays: [display]),
                                     model: model)
            self.display = display
            watchers.watch(fixture.visible(), display: display)
        }

        var key: String { display.id.storageKey }
        @MainActor var record: SplitWorkspaceStore.Record? { watchers.workspaceStore[watchers.workspaceKey(key)] }
        var untouched: Bool { fixture.state.withLock { $0.writes.isEmpty } }

        /// The window leaves the window list while its app says nothing about it: the recovery keeps looking.
        @MainActor func vanish() {
            let before = fixture.visible()
            let gone = fixture.windows[1]
            fixture.state.withLock { state in state.frontToBack.removeAll { $0 == gone } }
            watchers.watchers[key]?.stop()
            watchers.fillSoon(before, displayKey: key)
        }

        @MainActor func watchesOnly(_ indices: [Int]) -> Bool {
            let live = fixture.visible().filter { entry in indices.contains { fixture.windows[$0] == entry.window } }
            return live.count == indices.count && watchers.watchers[key]?.watches(live) == true
                && record?.recoveryPending == false && record?.group.count == indices.count
        }
    }

    private static func came(_ condition: () async -> Bool) async -> Bool {
        await eventually(condition)
        return await condition()
    }

    private static func dropsAfterAMove(_ checks: CheckList) async {
        let setup = Setup()
        defer { setup.watchers.stop() }
        setup.vanish()
        await eventually { setup.record?.survivors != nil }
        let (moved, gone) = (setup.fixture.windows[0], setup.fixture.windows[1])
        setup.fixture.state.withLock { state in
            state.frames[moved.windowID!]?.size.width = 900
            state.removed[gone.windowID!] = false
        }
        let done = await came { setup.watchers.pendingFills[setup.key] == nil }
        checks.expect(done && setup.untouched && setup.watchesOnly([0, 2]),
                      "A window moved since the close is left alone, and the windows left are watched")
    }

    private static func dropsOutOfRetries(_ checks: CheckList) async {
        let setup = Setup()
        defer { setup.watchers.stop() }
        setup.vanish()
        await eventually { setup.record?.survivors != nil }
        setup.watchers.cancelPendingWork()
        for retry in 1...SplitWatchers.recoveryRetryLimit {
            await setup.watchers.readAndArm(setup.display)
            checks.expect(setup.watchers.pendingResumes[setup.key] != nil && setup.record?.recoveryRetries == retry,
                          "Retry \(retry) of an unconfirmed close still runs")
            setup.watchers.cancelPendingWork()
        }
        await setup.watchers.readAndArm(setup.display)
        checks.expect(setup.watchers.pendingResumes[setup.key] == nil && setup.untouched && setup.watchesOnly([0, 2]),
                      "Out of retries, the recovery ends and the windows left are watched")
    }

    private static func dropsForAnExcludedApp(_ checks: CheckList) async {
        let setup = Setup()
        defer { setup.watchers.stop() }
        setup.model.settings.autoTileExcludedBundleIDs = ["closing"]
        setup.watchers.fillSoon(setup.fixture.visible(), displayKey: setup.key)
        let done = await came { setup.watchers.pendingFills[setup.key] == nil }
        checks.expect(done && setup.untouched && setup.watchesOnly([0, 2]),
                      "Excluding a member's app ends the recovery and watches the others")
    }

    private static func dropsForAWindowOnAnotherDisplay(_ checks: CheckList) async {
        let setup = Setup()
        defer { setup.watchers.stop() }
        let gone = setup.fixture.windows[1]
        setup.vanish()
        setup.fixture.state.withLock { $0.frames[gone.windowID!]?.origin.x = 5000 }
        let done = await came { setup.watchers.pendingFills[setup.key] == nil }
        checks.expect(done && setup.untouched && setup.watchesOnly([0, 2]),
                      "A member found on another display ends the recovery and the others are watched")
    }

    private static func waitsForUnreadWindows(_ checks: CheckList) async {
        for known in [false, true] {
            let setup = Setup()
            defer { setup.watchers.stop() }
            let silent = CGRect(x: 1400, y: 100, width: 900, height: 700)
            setup.unread.withLock { $0 = [silent] }
            if known {
                setup.watchers.workspaceStore[setup.watchers.workspaceKey(setup.key)]?.backgroundWindows = [
                    999: .init(pid: 999, frame: silent, coveringMembers: [])
                ]
            }
            setup.fixture.remove(1)
            setup.watchers.watchers[setup.key]?.handle(kAXUIElementDestroyedNotification, element: setup.fixture.windows[1].element)
            if known {
                let filled = await came { !setup.untouched }
                checks.expect(filled, "A silent window already known to lie behind the group doesn't hold up the fill")
                continue
            }
            await eventually { setup.record?.survivors != nil }
            try? await Task.sleep(for: SplitWatcher.settle + .milliseconds(200))
            checks.expect(setup.untouched && setup.record?.recoveryPending == true,
                          "A window that doesn't answer where the group stands holds the fill")
            setup.unread.withLock { $0 = [] }
            let filled = await came { !setup.untouched }
            checks.expect(filled, "The space is filled once that window answers")
        }
    }
}
