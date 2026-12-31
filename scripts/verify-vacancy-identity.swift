import AppKit
import os
import TesseraCore

extension VerifyObstructedClose {
    static func verifyVacancyIdentity(_ checks: CheckList) async {
        await rebuiltElement(checks)
        await returnedGroup(checks)
        await disabledDuringObstruction(checks)
        await twoQuickCloses(checks)
        await hiddenDuringUndo(checks)
        await undoOnAnotherDisplay(checks)
        await failedRollback(checks, byHand: false)
        await failedRollback(checks, byHand: true)
    }

    private static func rebuiltElement(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        let old = row.fixture.windows[2]
        let new = WindowRef(element: AXUIElementCreateApplication(old.pid + 70), pid: old.pid,
                            windowID: old.windowID, bundleID: old.bundleID)
        let ticket = row.watchers.windows.mutationContext.capture()
        let original = row.fixture.visible()
        guard let frame = original.first(where: { $0.window == old })?.frame else {
            return checks.expect(false, "An original window has a baseline")
        }
        func rejected(_ entries: ManagedWindowGroup) -> Bool {
            row.watchers.recoveryReferences(original, visible: entries, origin: row.origin, topology: ticket.topology) == nil
        }
        let different = WindowRef(element: new.element, pid: new.pid + 1, windowID: new.windowID, bundleID: new.bundleID)
        checks.expect(rejected([(new, frame.offsetBy(dx: 120, dy: 0))]) && rejected([(different, frame)])
                      && rejected([(old, frame), (new, frame)]),
                      "A moved, reassigned or ambiguous window ID cannot authorise a replacement")
        row.fixture.state.withLock { state in state.frontToBack = state.frontToBack.map { $0 == old ? new : $0 } }
        row.close()
        await row.settle()
        let frames = row.fixture.visible().map(\.frame)
        checks.expect(row.watchers.watchers[row.key]?.watched.contains(new) == true
                      && row.watchers.watchers[row.key]?.watched.contains(old) == false
                      && LearnedSplit.coverage(of: frames, in: Row.usable, gap: 0) > 0.999,
                      "The same unchanged window can answer through a rebuilt Accessibility element")
    }

    private static func returnedGroup(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        row.watchers.watchers[row.key]?.stop()
        row.watchers.resumeWorkspace(row.origin)
        await row.watchers.pendingResumes[row.key]?.value
        row.close()
        await row.settle()
        checks.expect(row.filled, "A close after a complete workspace read is covered before the deferred re-arm")
    }

    private static func disabledDuringObstruction(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        row.panel(inFront: true)
        row.close()
        await row.settle()
        row.watchers.model.settings.splitFillsClosedGap = false
        row.watchers.configurationChanged(row.watchers.model.settings)
        await row.dismiss()
        checks.expect(row.untouched && row.watchers.workspaceStore[row.origin]?.obstructedClose == nil,
                      "Switching off close recovery cancels a blocked repair")
    }

    private static func twoQuickCloses(_ checks: CheckList) async {
        let row = Row()
        defer { row.watchers.stop() }
        row.close()
        row.fixture.remove(2)
        await row.settle()
        let frames = row.fixture.visible().map(\.frame)
        checks.expect(frames.count == 2 && LearnedSplit.coverage(of: frames, in: Row.usable, gap: 0) > 0.999,
                      "Two quarters closing before the first look release both vacancies")
    }

    private static func hiddenDuringUndo(_ checks: CheckList) async {
        let windows = ClosePriorityFixture([
            ("first", ExecutorFixture.rect(0, 1920)), ("second", ExecutorFixture.rect(1920, 1920))
        ], frontToBack: [0, 1])
        let f = ExecutorFixture(windows)
        defer { f.watchers.stop() }
        f.watchers.watch(windows.visible(), display: f.display)
        let hidden = windows.windows[0]
        f.hiddenApps.withLock { $0 = [hidden.pid] }
        windows.state.withLock { $0.frontToBack.removeAll { $0 == hidden } }
        windows.remove(1)
        f.watchers.watchers[f.key]?.handle(kAXUIElementDestroyedNotification, element: windows.windows[1].element)
        await f.watchers.pendingFills[f.key]?.value
        await f.watchers.pendingArm?.value
        let suspended = f.watchers.workspaceStore[f.origin]
        checks.expect(suspended?.group.isEmpty == true && suspended?.reserved.map(\.window) == [hidden]
                      && suspended?.recoveryPending == true, "The last survivor is hidden when its neighbour closes")
        let undone = await f.undo()
        f.hiddenApps.withLock { $0 = [] }
        windows.state.withLock { $0.frontToBack = [hidden] }
        f.watchers.unhiddenApp(hidden.pid)
        await f.watchers.pendingResumes[f.key]?.value
        await f.watchers.pendingFills[f.key]?.value
        checks.expect(!undone && f.frame(0) == windows.usable && f.watchers.workspaceStore[f.origin]?.recoveryPending == false,
                      "Nothing to undo leaves the hidden survivor's recovery intact until it returns")
    }

    private static func undoOnAnotherDisplay(_ checks: CheckList) async {
        let windows = ClosePriorityFixture([
            ("first", ExecutorFixture.rect(0, 1920)), ("second", ExecutorFixture.rect(1920, 1920)),
            ("panel", CGRect(x: 2300, y: 200, width: 800, height: 400)), ("other", ExecutorFixture.rect(4000, 1200))
        ], frontToBack: [0, 1, 3])
        let f = ExecutorFixture(windows, secondDisplay: true, visible: { frame, _, _, retained in
            windows.visible(on: frame, retaining: retained)
        })
        defer { f.watchers.stop() }
        _ = await f.service.apply(ExecutorFixture.rect(4500, 1300), to: windows.windows[3],
                                  primaryHeight: windows.usable.height, crossingDisplays: false)
        f.watchers.watch(windows.visible(on: f.display.frame, retaining: []), display: f.display)
        windows.state.withLock { $0.frontToBack.insert(windows.windows[2], at: 0) }
        windows.remove(1)
        f.watchers.watchers[f.key]?.handle(kAXUIElementDestroyedNotification, element: windows.windows[1].element)
        await f.watchers.pendingFills[f.key]?.value
        await f.watchers.pendingArm?.value
        let waiting = f.watchers.workspaceStore[f.origin]?.obstructedClose != nil
        let undone = await f.undo()
        do { _ = try await f.executor.redoLast() }
        catch { checks.expect(false, "Redo on the second display succeeds") }
        windows.remove(2)
        await f.watchers.readAndArm(f.display)
        await f.watchers.pendingFills[f.key]?.value
        checks.expect(waiting && undone && f.frame(3) == ExecutorFixture.rect(4500, 1300) && f.frame(0) == windows.usable,
                      "Undo and Redo on a different display leave a confirmed blocked close eligible to recover")
    }

    private static func failedRollback(_ checks: CheckList, byHand: Bool) async {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let row = Row(write: { fixture, frame, window, crossing in
            let attempt = attempts.withLock { $0 += 1; return $0 }
            if attempt == 1 {
                var partial = frame
                partial.size.width -= 180
                _ = fixture.write(partial, window, crossing)
                return false
            }
            if attempt == 2 { return false }
            return fixture.write(frame, window, crossing)
        })
        defer { row.watchers.stop() }
        let panel = row.fixture.windows[4], moved = row.fixture.windows[2]
        row.fixture.state.withLock { $0.frames[panel.windowID!] = CGRect(x: 3000, y: 220, width: 700, height: 600) }
        row.panel(inFront: true)
        row.close()
        await row.settle()
        checks.expect(attempts.withLock { $0 } == 2 && row.fixture.read(moved)?.width == 1740,
                      "A panel over a stationary tile requires rollback when a neighbour only partly resizes")
        if byHand { row.fixture.state.withLock { $0.frames[moved.windowID!]?.size.width = 1540 } }
        await retry(row)
        if byHand {
            checks.expect(row.fixture.read(moved)?.width == 1540, "A hand change after a refused rollback wins")
        } else {
            checks.expect(row.filled, "A refused rollback keeps the observed partial frame for a safe retry")
            let undo = await row.watchers.windows.undoLast()
            checks.expect(undo.restored && row.fixture.read(moved) == CGRect(x: 1920, y: 0, width: 960, height: 1050),
                          "Undo returns to the original quarter after a refused rollback and successful retry")
        }
    }
}
