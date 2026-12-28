import AppKit
import os
import TesseraCore

/// The regular check slows down on an idle Mac and stops on a locked one; a focus change re-reads only the displays it
/// can have touched.
@MainActor
enum VerifyIdleChecks {
    private final class Mac {
        var away = false, idle = 0.0, focused: WindowRef?
    }

    static func run() async throws {
        let checks = CheckList()
        verifyPace(checks)
        await verifyFocusScope(checks)
        try checks.finish()
    }

    private static func verifyPace(_ checks: CheckList) {
        let fixture = ClosePriorityFixture([("a", VerifyClosePriority.rect(0, 1920)), ("b", VerifyClosePriority.rect(1920, 1920))],
                                           frontToBack: [0, 1])
        let (watchers, _, display) = VerifyClosePriority.setup(fixture)
        defer { watchers.stop() }
        let mac = Mac()
        watchers.attendance = .init(isAway: { mac.away }, idleSeconds: { mac.idle })
        watchers.watch(fixture.visible(), display: display)
        checks.expect(watchers.lifecycleTimer?.timeInterval == 1, "Windows are checked every second while the Mac is in use")
        mac.idle = 60
        watchers.ensureLifecycleTimer()
        checks.expect(watchers.lifecycleTimer?.timeInterval == 10, "An idle Mac is checked every ten seconds")
        let origin = watchers.workspaceKey(display.id.storageKey)
        watchers.workspaceStore[origin]?.recoveryPending = true
        watchers.ensureLifecycleTimer()
        checks.expect(watchers.lifecycleTimer?.timeInterval == 1, "A recovery still due keeps the check at a second")
        watchers.workspaceStore[origin]?.recoveryPending = false
        mac.away = true
        let timer = watchers.lifecycleTimer
        timer?.fire()
        checks.expect(watchers.lifecycleTimer == nil && timer?.isValid == false, "The check stops itself on a locked Mac")
        (mac.away, mac.idle) = (false, 0)
        watchers.ensureLifecycleTimer()
        checks.expect(watchers.lifecycleTimer?.timeInterval == 1, "The check runs every second again after the Mac is unlocked")
    }

    private static func verifyFocusScope(_ checks: CheckList) async {
        let model = SettingsModel()
        model.settings.splitTilesNewWindow = false  // the regular check would look at this Mac's own windows
        let screens = (0..<3).map { (index: Int) -> DisplayContext in
            let frame = CGRect(x: index * 1000, y: 0, width: 1000, height: 800)
            return DisplayContext(id: DisplayID(vendor: 61, model: 62, serial: UInt32(index + 1), uuid: nil),
                           visibleFrame: frame,
                           range: ColumnRange(minCols: 1, maxCols: 4, defaultCols: 2, maxRows: 2, isPortrait: false),
                           profile: DisplayProfile(columns: 2, gap: 0, padding: 0))
        }
        let context = WindowMutationContext(topology: {
            WindowTopology(primary: 1, displays: screens.enumerated().map { index, screen in
                .init(number: CGDirectDisplayID(index + 1), key: screen.id.storageKey, bounds: screen.frame)
            })
        }, workspaces: { Dictionary(uniqueKeysWithValues: screens.map { ($0.id.storageKey, 1) }) })
        let refs = [pid_t(971_000), 971_001].map { (pid: pid_t) -> WindowRef in
            WindowRef(element: AXUIElementCreateApplication(pid), pid: pid, windowID: CGWindowID(pid), bundleID: "fixture.\(pid)")
        }
        let state = OSAllocatedUnfairLock(initialState: (reads: [Int](), at: [0, 1]))
        let service = WindowService(
            readFrame: { ref in
                guard let index = refs.firstIndex(of: ref) else { return nil }
                let display = state.withLock { $0.at[index] }
                return CGRect(x: display * 1000 + 100, y: 100, width: 400, height: 400)
            }, writeFrame: { _, _, _ in true },
            visibleWindows: { frame, _, _, _ in state.withLock { $0.reads.append(Int(frame.minX) / 1000) }; return [] },
            mutationContext: context)
        let watchers = SplitWatchers(windows: service, displays: DisplayService(settings: { model.settings }, displays: screens), model: model)
        defer { watchers.stop() }
        let mac = Mac()
        mac.focused = refs[0]
        // Away, so the timer stays off and only the checks made here run.
        watchers.attendance = .init(isAway: { true }, idleSeconds: { mac.idle })
        let usual = SplitWatchers.focusedWindow
        SplitWatchers.focusedWindow = { _ in mac.focused }
        defer { SplitWatchers.focusedWindow = usual }

        func scanned(_ begin: () -> Void) async -> [Int] {
            state.withLock { $0.reads = [] }
            begin()
            await watchers.pendingArm?.value
            watchers.pendingArm = nil
            return state.withLock { $0.reads }
        }
        checks.expect(await scanned { watchers.armSoon() } == [0, 1, 2], "Any other change re-reads every display")
        checks.expect(await scanned { watchers.armFocusedSoon() } == [0], "A focus change re-reads only its own display")
        mac.focused = refs[1]
        checks.expect(await scanned { watchers.armFocusedSoon() } == [0, 1], "It re-reads the display the focus left, too")
        state.withLock { $0.at[1] = 2 }
        mac.focused = refs[0]
        checks.expect(await scanned { watchers.armFocusedSoon() } == [0, 1, 2], "A window dragged to a third display brings that one in")
        // ⌘-dragged into place on the third display, with no focus change there.
        let third = screens[2].id.storageKey
        mac.focused = refs[1]
        state.withLock { $0.at[1] = 1 }
        _ = await scanned { watchers.armSoon() }
        checks.expect(await scanned { watchers.checkMissingWindows() } == [], "The regular check leaves displays read a moment ago alone")
        watchers.lastScans[third] = .now - SplitWatchers.scanLimit
        mac.idle = 60
        checks.expect(await scanned { watchers.checkMissingWindows() } == [], "An idle Mac's displays aren't read again")
        mac.idle = 0
        checks.expect(await scanned { watchers.checkMissingWindows() }.contains(2),
                      "A display nobody focused is read again within ten seconds while the Mac is in use")
        checks.expect(await scanned { watchers.checkMissingWindows() } == [], "It then waits its turn again")
        watchers.lastScans[third] = .now - SplitWatchers.scanLimit
        checks.expect(await scanned { watchers.armFocusedSoon() }.contains(2), "A focus change elsewhere brings an overdue display in")
        mac.focused = refs[0]
        checks.expect(await scanned { watchers.armSoon(); watchers.armFocusedSoon() } == [0, 1, 2],
                      "A focus change doesn't cut short a full re-read still to come")
    }
}
