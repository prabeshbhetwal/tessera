import AppKit
import os
import TesseraCore

extension VerifyObstructedClose {
    static func verifyRecoveryRetries(_ checks: CheckList) async {
        helperSurfaces(checks)
        await clearsWithoutFocusChange(checks)
        await panelMovesAside(checks)
        await refusedCommand(checks)
        await partialThenBlocked(checks)
        await activeSibling(checks)
        await timeout(checks)
        await partialWrite(checks, byHand: false)
        await partialWrite(checks, byHand: true)
        await retryAfterRefusal(checks)
        await undoBeforeRetry(checks)
        await incompleteScan(checks)
        await orderedOutDuringFill(checks)
        await closeAfterDisplayReturns(checks)
    }

    private static func helperSurfaces(_ checks: CheckList) {
        let row = Row()
        defer { row.watchers.stop() }
        var list = row.fixture.windowServerRows()
        list[0][kCGWindowAlpha as String] = 0.0
        list[1][kCGWindowBounds as String] = CGRect(x: 0, y: 0, width: 119, height: 80).dictionaryRepresentation
        list[2][kCGWindowBounds as String] = CGRect(x: 0, y: 0, width: 120, height: 80).dictionaryRepresentation
        list[3][kCGWindowBounds as String] = nil
        let ids = Set(SplitWatchers.onScreenWindowsByPID(from: list).values.joined())
        checks.expect(ids == Set([3, 1].compactMap { row.fixture.windows[$0].windowID }),
                      "Window scans skip zero-alpha and tiny helpers but still inspect unknown bounds and the minimum size")
    }

    /// No focus notification when the transient panel goes. The usual lifecycle check sees it disappear.
    private static func clearsWithoutFocusChange(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        row.watchers.attendance = .init(isAway: { false }, idleSeconds: { 90 })
        row.panel(inFront: true)
        row.close()
        await row.settle()
        row.watchers.ensureLifecycleTimer()
        checks.expect(row.watchers.lifecycleTimer?.timeInterval == SplitWatchers.checkInterval,
                      "The obstruction deadline still gets a timely check on an idle Mac")
        row.watchers.windows.mutationContext.invalidateTopology()
        row.fixture.remove(4)
        row.watchers.checkMissingWindows(rows: row.fixture.windowServerRows())
        await row.watchers.pendingArm?.value
        await row.settle()
        checks.expect(row.filled, "The regular identity check catches a blocker disappearing without a focus change")
    }

    private static func refusedCommand(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        row.panel(inFront: true)
        row.close()
        await row.settle()
        let context = row.watchers.windows.mutationContext
        let original = context.capture()
        let snapshot = row.watchers.snapshotWorkspace(row.key, ticket: original)
        guard let ticket = context.overridingLayouts(original, on: [row.key]) else {
            return checks.expect(false, "The simulated command has the current workspace")
        }
        row.watchers.explicitLayout(on: [row.key], ticket: ticket)
        row.watchers.resumeInterrupted([snapshot], ticket: ticket)
        await row.dismiss()
        checks.expect(row.filled, "A refused command leaves the pending vacancy eligible to recover")
    }

    private static func partialThenBlocked(_ checks: CheckList) async {
        let first = OSAllocatedUnfairLock(initialState: true)
        let row = Row(write: { fixture, frame, window, crossing in
            if first.withLock({ flag in defer { flag = false }; return flag }) {
                var partial = frame
                partial.size.width -= 260
                _ = fixture.write(partial, window, crossing)
                return false
            }
            return fixture.write(frame, window, crossing)
        })
        defer { row.watchers.stop() }
        row.close()
        await row.settle()
        row.panel(inFront: true)
        await retry(row)
        checks.expect(row.watchers.workspaceStore[row.origin]?.obstructedClose != nil,
                      "A temporary obstruction after an incomplete write uses the original coverage")
        await row.dismiss()
        checks.expect(row.filled, "The repair continues from the original tiles when the blocker disappears")
        let undo = await row.watchers.windows.undoLast()
        checks.expect(undo.restored && row.fixture.read(row.fixture.windows[2]) == CGRect(x: 1920, y: 0, width: 960, height: 1050),
                      "One Undo reverses both halves of a repair interrupted by an obstruction")
    }

    private static func activeSibling(_ checks: CheckList) async {
        var probe = SplitWatchers.ProcessProbe.live
        probe.appInfo = { _ in ("same.app", false, true) }
        let row = Row(probe: probe)
        defer { row.watchers.stop() }
        await row.watchers.watchers[row.key]?.baselineTask?.value
        let panel = row.fixture.windows[4], tile = row.fixture.windows[2]
        let sibling = WindowRef(element: panel.element, pid: tile.pid, windowID: panel.windowID, bundleID: tile.bundleID)
        row.fixture.state.withLock { $0.frontToBack.append(sibling) }
        row.watchers.rememberBackgroundWindows(row.fixture.windowServerRows())
        let group = row.fixture.visible()
        let entry = (window: sibling, frame: CoordinateSpace.fromAX(row.fixture.read(panel)!, primaryHeight: Row.usable.height))
        let background = row.watchers.workspaceStore[row.origin]?.backgroundWindows ?? [:]
        let departed = group.filter { $0.window == row.fixture.windows[1] }
        let raised = row.watchers.blockingWindows(in: [entry] + group, group: group, departed: departed, background: background)
        checks.expect(raised.map(\.window) == [sibling], "A newly raised sibling still blocks recovery")
        row.close()
        await row.settle()
        checks.expect(row.filled, "An active app's known background sibling behind its tile does not block recovery")
    }

    private static func timeout(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        row.panel(inFront: true)
        row.close()
        await row.settle()
        row.watchers.workspaceStore[row.origin]?.obstructedClose?.expires = .now
        await row.dismiss()
        checks.expect(row.untouched && row.watchers.workspaceStore[row.origin]?.obstructedClose == nil,
                      "A window closing long after a blocked repair does not trigger an old move")
    }

    private static func panelMovesAside(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        row.panel(inFront: true)
        row.close()
        await row.settle()
        let panel = row.fixture.windows[4]
        let away = CGRect(x: 3000, y: 220, width: 700, height: 600)
        row.fixture.state.withLock { $0.frames[panel.windowID!] = away }
        row.watchers.checkMissingWindows(rows: row.fixture.windowServerRows())
        await row.watchers.pendingArm?.value
        await row.settle()
        checks.expect(row.filled && row.fixture.read(panel) == away,
                      "Moving the panel over a stationary tile lets the other tiles repair their gap")
    }

    static func retry(_ row: Row) async {
        row.watchers.workspaceStore[row.origin]?.retryAfter = .now
        row.watchers.retryPendingRecoveries()
        await row.watchers.pendingResumes[row.key]?.value
        await row.settle()
    }

    private static func partialWrite(_ checks: CheckList, byHand: Bool) async {
        let first = OSAllocatedUnfairLock(initialState: true)
        let row = Row(write: { fixture, frame, window, crossing in
            if first.withLock({ flag in defer { flag = false }; return flag }) {
                var partial = frame
                partial.size.width -= 180
                _ = fixture.write(partial, window, crossing)
                return false
            }
            return fixture.write(frame, window, crossing)
        })
        defer { row.watchers.stop() }
        row.close()
        await row.settle()
        let moved = row.fixture.windows[2]
        checks.expect(row.fixture.read(moved)?.width == 1740 && row.watchers.workspaceStore[row.origin]?.recoveryPending == true,
                      "A partial write leaves a smaller gap to repair")
        if byHand { row.fixture.state.withLock { $0.frames[moved.windowID!]?.size.width = 1540 } }
        await retry(row)
        if byHand {
            checks.expect(row.fixture.read(moved)?.width == 1540, "A hand adjustment after a partial write is left alone")
        } else {
            checks.expect(row.filled, "A partial write by Tessera is not mistaken for a hand adjustment on retry")
            let undo = await row.watchers.windows.undoLast()
            checks.expect(undo.restored && row.fixture.read(moved) == CGRect(x: 1920, y: 0, width: 960, height: 1050),
                          "One Undo reverses the repair including the first incomplete write")
        }
    }

    private static func retryAfterRefusal(_ checks: CheckList) async {
        let refuse = OSAllocatedUnfairLock(initialState: true)
        let row = Row(write: { fixture, frame, window, crossing in
            !refuse.withLock { $0 } && fixture.write(frame, window, crossing)
        })
        defer { row.watchers.stop() }
        row.panel(inFront: false)
        await row.watchers.watchers[row.key]?.baselineTask?.value
        row.watchers.rememberBackgroundWindows(row.fixture.windowServerRows())
        row.close()
        await row.settle()
        checks.expect(row.watchers.workspaceStore[row.origin]?.recoveryPending == true,
                      "A refused fill over a previously covered window still has a retry")
        refuse.withLock { $0 = false }
        await retry(row)
        checks.expect(row.filled, "A retry keeps the evidence that a window was under the departed tile")
    }

    private static func undoBeforeRetry(_ checks: CheckList) async {
        let row = Row(write: { _, _, _, _ in false })
        defer { row.watchers.stop() }
        row.close()
        await row.settle()
        let pending = row.watchers.workspaceStore[row.origin]?.recoveryPending
        row.watchers.undoSupersedesRecovery(on: [row.key])
        checks.expect(pending == true && row.watchers.workspaceStore[row.origin]?.recoveryPending == false
                      && row.watchers.workspaceStore[row.origin]?.recovery == nil,
                      "Undo between attempts supersedes a recovery during the delayed retry interval")
    }

    private static func incompleteScan(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        await row.watchers.watchers[row.key]?.baselineTask?.value
        row.watchers.watchers[row.key]?.stop()
        let second = row.fixture.windows[1]
        row.fixture.state.withLock { $0.frontToBack.removeAll { $0 == second } }
        row.unread.withLock { $0 = [CGRect(x: 960, y: 0, width: 960, height: 1050)] }
        await row.watchers.readAndArm(row.display)
        checks.expect(row.watchers.workspaceStore[row.origin]?.group.count == 4 && row.untouched,
                      "A partial AX read cannot replace a suspended group with the three readable windows")
        row.unread.withLock { $0 = [] }
        row.fixture.remove(1)
        await row.watchers.readAndArm(row.display)
        await row.settle()
        checks.expect(row.filled, "A confirmed close after that incomplete read still fills the missing slot")
    }

    private static func orderedOutDuringFill(_ checks: CheckList) async {
        var facts = WindowFacts()
        facts.isOnADesktop = { _ in false }
        let listed = OSAllocatedUnfairLock(initialState: false)
        facts.listedWindows = { _ in listed.withLock { $0 ? [] : nil } }
        let row = Row(facts: facts)
        defer { row.watchers.stop() }
        row.close()
        let orderedOut = row.fixture.windows[2]
        row.fixture.state.withLock { $0.frontToBack.removeAll { $0 == orderedOut } }
        try? await Task.sleep(for: SplitWatcher.settle * 3)
        checks.expect(row.untouched, "An unknown AX window list cannot confirm a second close")
        listed.withLock { $0 = true }
        for _ in 0..<80 {
            if !row.untouched { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        let visible = row.fixture.visible().sorted { $0.frame.minX < $1.frame.minX }
        checks.expect(visible.count == 2 && visible[0].frame.maxX == visible[1].frame.minX,
                      "A second window ordered out while the watch was stopped also releases its space")
    }

    private static func closeAfterDisplayReturns(_ checks: CheckList) async {
        let fixture = WorkspaceFixture(elementPID: ProcessInfo.processInfo.processIdentifier)
        let ready = OSAllocatedUnfairLock(initialState: true)
        let context = WindowMutationContext(topology: fixture.topology, workspaces: fixture.spaces)
        let model = SettingsModel()
        model.settings.snapSeconds = 0
        let displays = DisplayService(settings: { model.settings }, snapshotProvider: {
            ready.withLock { $0 } ? fixture.displays() : Array(fixture.displays().prefix(1))
        })
        let service = WindowService(readFrame: fixture.read, writeFrame: fixture.write,
            visibleWindows: { frame, _, _, _ in fixture.visible(frame) },
            removalKind: { window in fixture.state.withLock { $0.removed[window.windowID!] } }, mutationContext: context)
        let watchers = SplitWatchers(windows: service, displays: displays, model: model)
        defer { watchers.stop() }
        let display = displays.displays[1]
        watchers.watch(fixture.visible(display.frame), display: display)
        ready.withLock { $0 = false }
        watchers.contextsChanged(spaceNotification: false)
        fixture.state.withLock { $0.visible[WorkspaceFixture.b]?[21] = [520004]; $0.removed[520003] = false }
        ready.withLock { $0 = true }
        await watchers.convergenceTask?.value
        await watchers.pendingResumes[WorkspaceFixture.b]?.value
        await watchers.pendingFills[WorkspaceFixture.b]?.value
        checks.expect(fixture.read(fixture.refs[3]) == CGRect(x: 1000, y: 0, width: 600, height: 900),
                      "When AppKit catches up to WindowServer, the returning display checks its old group for closes")
    }
}
