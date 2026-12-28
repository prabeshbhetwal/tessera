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
        verifyGapChange(checks)
        verifyRememberedSplitIsKept(checks)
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

    private static func verifyGapChange(_ checks: CheckList) {
        let fixture = ClosePriorityFixture([(chat, rect(0, 1200)), (editor, rect(1200, 2640))], frontToBack: [0, 1], usable: usable)
        let (watchers, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: usable)
        defer { watchers.stop() }
        _ = watchers.save(fixture.visible(), display: display)
        let wider = DisplayContext(id: display.id, visibleFrame: display.visibleFrame, range: display.range,
                                   profile: DisplayProfile(columns: 6, gap: 20, padding: 0))
        let frames = model.settings.learnedFrames(for: fixture.visible(), display: wider) ?? []
        checks.expect(frames.count == 2 && zip(frames, [rect(0, 1190), rect(1210, 2630)]).allSatisfy { WindowService.matches($0, $1) },
                      "A split remembered with no gap opens up around the same divider when the gap becomes 20")
        checks.expect(model.settings.learnedFrames(for: fixture.visible(), display: display)?.first?.width == 1200,
                      "The same split is unchanged at the gap it was made with")
    }

    private static func verifyRememberedSplitIsKept(_ checks: CheckList) {
        let fixture = ClosePriorityFixture([(chat, rect(0, 1200)), (editor, rect(1200, 2640))], frontToBack: [0, 1], usable: usable)
        let (watchers, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: usable)
        defer { watchers.stop() }
        _ = watchers.save(fixture.visible(), display: display)
        for index in 0...SplitMemory.capacity {
            let other = LearnedSplit(key: SplitKey(display: display.id.storageKey, bundleIDs: ["other.\(index)"]), slots: [], updated: .now)
            model.settings.learnedSplits = SplitMemory.upsert(other, into: model.settings.learnedSplits)
        }
        let kept = SplitMemory.lookup(SplitKey(fixture.visible(), on: display), in: model.settings.learnedSplits)
        checks.expect(kept != nil && model.settings.learnedSplits.count == SplitMemory.capacity,
                      "A split saved with Remember Split is never pushed out by splits Tessera learns itself")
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
