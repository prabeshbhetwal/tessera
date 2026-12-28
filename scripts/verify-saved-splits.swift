import AppKit
import TesseraCore

/// A remembered split is used exactly as it was saved: when its apps' windows open and when Tessera starts.
@MainActor
enum VerifySavedSplits {
    private static let usable = CGRect(x: 0, y: 0, width: 3840, height: 1050)
    private static let chat = "fixture.chat", editor = "fixture.editor"

    static func run() async throws {
        let checks = CheckList()
        await verifyNarrowSplitOnOpen(checks)
        await verifyNarrowSplitAtStartup(checks)
        try checks.finish()
    }

    /// 400 pt is under the 640 pt minimum for tiles Tessera sizes itself.
    private static func verifyNarrowSplitOnOpen(_ checks: CheckList) async {
        let fixture = ClosePriorityFixture([(editor, rect(900, 2000)), (chat, rect(0, 1200))], frontToBack: [0], usable: usable)
        let old = fixture.windows[0], new = fixture.windows[1]
        let probe = SplitWatchers.ProcessProbe(
            onScreenWindows: { [old.pid: [old.windowID!], new.pid: [new.windowID!]] }, hiddenPIDs: { [] },
            appInfo: { ($0 == new.pid ? new.bundleID : old.bundleID, false, $0 == new.pid) })
        let (watchers, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: usable, probe: probe)
        defer { watchers.stop() }
        model.settings.learnedSplits = [narrowSplit(display.id.storageKey)]
        fixture.state.withLock { $0.frontToBack = [new, old] }
        watchers.joinSoon(pid: new.pid, launched: true)
        await eventually { watchers.pendingJoins.isEmpty }
        checks.expect(matches(fixture, [rect(400, 3440), rect(0, 400)]),
                      "A window that opens takes its 400 pt place in a remembered split")
    }

    private static func verifyNarrowSplitAtStartup(_ checks: CheckList) async {
        let fixture = ClosePriorityFixture([(editor, rect(1000, 2840)), (chat, rect(0, 2000))], frontToBack: [1, 0], usable: usable)
        let (watchers, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: usable)
        defer { watchers.stop() }
        model.settings.learnedSplits = [narrowSplit(display.id.storageKey)]
        await watchers.restoreKnownGroups()
        checks.expect(matches(fixture, [rect(400, 3440), rect(0, 400)]),
                      "Starting Tessera puts stacked windows back in a remembered split with a 400 pt tile")
    }

    private static func narrowSplit(_ display: String) -> LearnedSplit {
        LearnedSplit(key: SplitKey(display: display, bundleIDs: [chat, editor]),
                     slots: [Slot(bundleID: chat, rect: UnitRect(rect(0, 400), in: usable)),
                             Slot(bundleID: editor, rect: UnitRect(rect(400, 3440), in: usable))],
                     updated: Date(timeIntervalSinceReferenceDate: 1))
    }

    private static func matches(_ fixture: ClosePriorityFixture, _ expected: [CGRect]) -> Bool {
        zip(fixture.windows, expected).allSatisfy {
            WindowService.matches(CoordinateSpace.fromAX(fixture.read($0)!, primaryHeight: usable.height), $1)
        }
    }

    private static func rect(_ x: CGFloat, _ width: CGFloat) -> CGRect { CGRect(x: x, y: 0, width: width, height: 1050) }
}
