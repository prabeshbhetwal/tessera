import AppKit
import TesseraCore

/// A remembered split is used exactly as it was saved: when its apps' windows open and when Tessera starts.
@MainActor
enum VerifySavedSplits {
    static let usable = CGRect(x: 0, y: 0, width: 3840, height: 1050)
    static let chat = "fixture.chat", editor = "fixture.editor"

    static func run() async throws {
        let checks = CheckList()
        await verifyNarrowSplitOnOpen(checks)
        await verifyNarrowSplitAtStartup(checks)
        await verifyJoinLeavesSilentWindowsClear(checks)
        await verifyCloseCountsAsUse(checks)
        await verifySizesCountAsUse(checks)
        verifyGapChange(checks)
        verifyRememberedSplitIsKept(checks)
        verifyOwnWritesKeepLayouts(checks)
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
        model.settings.learnedSplits = [narrowSplit(display.id.storageKey), otherSplit(display.id.storageKey)]
        fixture.state.withLock { $0.frontToBack = [new, old] }
        watchers.joinSoon(pid: new.pid, launched: true)
        await eventually { watchers.pendingJoins.isEmpty }
        checks.expect(model.settings.learnedSplits.last?.key.apps == [chat, editor], "Using a split for a window that opens counts as a use")
        checks.expect(matches(fixture, [rect(400, 3440), rect(0, 400)]),
                      "A window that opens takes its 400 pt place in a remembered split")
    }

    private static func verifyNarrowSplitAtStartup(_ checks: CheckList) async {
        let fixture = ClosePriorityFixture([(editor, rect(1000, 2840)), (chat, rect(0, 2000))], frontToBack: [1, 0], usable: usable)
        let (watchers, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: usable)
        defer { watchers.stop() }
        model.settings.learnedSplits = [narrowSplit(display.id.storageKey), otherSplit(display.id.storageKey)]
        await watchers.restoreKnownGroups()
        checks.expect(model.settings.learnedSplits.last?.key.apps == [chat, editor], "Using a split at startup counts as a use")
        checks.expect(matches(fixture, [rect(400, 3440), rect(0, 400)]),
                      "Starting Tessera puts stacked windows back in a remembered split with a 400 pt tile")
    }

    /// The last look goes ahead without an app that doesn't answer, but not over a window of it that stands clear.
    private static func verifyJoinLeavesSilentWindowsClear(_ checks: CheckList) async {
        // The group covers 900 to 2900: a silent window stands clear of it, partly under it, or wholly under it.
        for left: CGFloat in [3200, 2700, 1500] {
            let fixture = ClosePriorityFixture([(editor, rect(900, 2000)), (chat, rect(0, 1200))], frontToBack: [1, 0], usable: usable)
            let silent = CGRect(x: left, y: 100, width: 500, height: 700)
            let (watchers, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: usable, unread: { [silent] })
            defer { watchers.stop() }
            let key = display.id.storageKey, old = fixture.windows[0]
            model.settings.learnedSplits = [narrowSplit(key)]
            let (look, reason) = await watchers.join(SplitWatchers.JoinRequest(
                pid: fixture.windows[1].pid, trigger: "test", origin: watchers.windows.mutationContext.capture(), known: [key: [old]],
                groups: [key: [old]], startsGroups: false, restored: false, existing: [], restoringMinimised: false,
                freshApp: true, holds: false, settles: false, waiting: nil, lastAttempt: true, displaysOnly: [key]))
            if left != 1500 {
                checks.expect(look == .notFound && reason == "appNotAnswering" && fixture.state.withLock { $0.writes.isEmpty },
                              "A join covers no more of a window that doesn't answer and stands \(left == 3200 ? "clear of" : "partly under") the group")
            } else {
                checks.expect(look == .tiled && matches(fixture, [rect(400, 3440), rect(0, 400)]),
                              "A silent window already under the group doesn't stop its last attempt")
            }
        }
    }

    private static func verifyCloseCountsAsUse(_ checks: CheckList) async {
        let fixture = ClosePriorityFixture([(chat, rect(0, 1200)), (editor, rect(1200, 1400)), ("fixture.third", rect(2600, 1240))],
                                           frontToBack: [0, 1, 2], usable: usable)
        let (watchers, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: usable)
        defer { watchers.stop() }
        let key = display.id.storageKey
        model.settings.learnedSplits = [narrowSplit(key), otherSplit(key)]
        watchers.watch(fixture.visible(), display: display)
        fixture.remove(2)
        watchers.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[2].element)
        await eventually { matches(fixture, [rect(0, 400), rect(400, 3440)], first: 2) && watchers.pendingFills[key] == nil }
        checks.expect(matches(fixture, [rect(0, 400), rect(400, 3440)], first: 2)
                          && model.settings.learnedSplits.last?.key.apps == [chat, editor],
                      "Using a split after a window closes counts as a use")
    }

    /// No split is saved for the two windows left, so the fill takes one's width from a split it shares with another app.
    private static func verifySizesCountAsUse(_ checks: CheckList) async {
        let fixture = ClosePriorityFixture([(chat, rect(0, 1200)), ("fixture.second", rect(1200, 1400)), ("fixture.third", rect(2600, 1240))],
                                           frontToBack: [0, 1, 2], usable: usable)
        let (watchers, model, display) = VerifySplitReopen.makeWatchers(fixture: fixture, usable: usable)
        defer { watchers.stop() }
        let key = display.id.storageKey
        model.settings.learnedSplits = [
            LearnedSplit(key: SplitKey(display: key, bundleIDs: [chat, editor]),
                         slots: [Slot(bundleID: chat, rect: UnitRect(rect(0, 1000), in: usable)),
                                 Slot(bundleID: editor, rect: UnitRect(rect(1000, 2840), in: usable))],
                         updated: Date(timeIntervalSinceReferenceDate: 1),
                         resizePreferences: [SplitResizePreference(slot: Slot(bundleID: chat, rect: UnitRect(rect(0, 1000), in: usable)),
                                                                   count: 3, updated: Date(timeIntervalSinceReferenceDate: 1))]),
            otherSplit(key)]
        watchers.watch(fixture.visible(), display: display)
        fixture.remove(2)
        watchers.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[2].element)
        await eventually { matches(fixture, [rect(0, 1000), rect(1000, 2840)], first: 2) && watchers.pendingFills[key] == nil }
        checks.expect(matches(fixture, [rect(0, 1000), rect(1000, 2840)], first: 2),
                      "Closing a window gives one left the width it has in another remembered split")
        checks.expect(model.settings.learnedSplits.last?.key.apps == [chat, editor],
                      "Taking only a size from a remembered split counts as a use")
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

    /// Work under way holds a ticket. Learning must not retire it; forgetting or importing splits must.
    private static func verifyOwnWritesKeepLayouts(_ checks: CheckList) {
        let fixture = ExecutorFixture(ClosePriorityFixture([(chat, ExecutorFixture.rect(0, 1200)), (editor, ExecutorFixture.rect(1200, 2640))],
                                                           frontToBack: [0, 1]))
        defer { fixture.watchers.stop() }
        let (model, watchers, context, key) = (fixture.model, fixture.watchers, fixture.service.mutationContext, fixture.key)
        let group = fixture.windows.visible()
        watchers.watch(group, display: fixture.display)
        let before = model.settings, ticket = context.capture()
        _ = watchers.watchers[key]?.save(group, display: fixture.display, onlyIfChanged: true, resizedByHand: group[0].window)
        checks.expect(fixture.saved([0, 1]) != nil && context.isCurrent(ticket, on: [key]) && watchers.layoutSettingsMatch(before, on: key),
                      "Learning a split leaves the display's other work going")
        model.settings.learnedSplits = []
        checks.expect(!context.isCurrent(ticket, on: [key]), "Forgetting a split stops work planned with it")
        let later = context.capture()
        var imported = model.settings
        imported.learnedSplits = before.learnedSplits + [narrowSplit(key)]
        model.applyImportedSettings(imported)
        checks.expect(!context.isCurrent(later, on: [key]), "Importing splits stops work planned without them")
    }

    static func narrowSplit(_ display: String) -> LearnedSplit {
        LearnedSplit(key: SplitKey(display: display, bundleIDs: [chat, editor]),
                     slots: [Slot(bundleID: chat, rect: UnitRect(rect(0, 400), in: usable)),
                             Slot(bundleID: editor, rect: UnitRect(rect(400, 3440), in: usable))],
                     updated: Date(timeIntervalSinceReferenceDate: 1))
    }

    private static func otherSplit(_ display: String) -> LearnedSplit {
        LearnedSplit(key: SplitKey(display: display, bundleIDs: ["fixture.other"]), slots: [], updated: Date(timeIntervalSinceReferenceDate: 2))
    }

    static func matches(_ fixture: ClosePriorityFixture, _ expected: [CGRect], first count: Int = .max) -> Bool {
        zip(fixture.windows.prefix(count), expected).allSatisfy {
            WindowService.matches(CoordinateSpace.fromAX(fixture.read($0)!, primaryHeight: usable.height), $1)
        }
    }

    static func rect(_ x: CGFloat, _ width: CGFloat) -> CGRect { CGRect(x: x, y: 0, width: width, height: 1050) }
}
