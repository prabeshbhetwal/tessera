import AppKit
import os
import TesseraCore

/// One `SplitWatcher` per display, kept armed so a hand adjustment reflows the neighbours without a Tile first.
/// Once Tessera's moves settle, at launch, after a display change and after a settings change, every display whose
/// windows sit side by side (two or more that `SplitLearner` accepts as a split) is watched. A display already watching
/// that same group keeps its watch, so its baseline and Tile Evenly's no-learn watch survive.
@MainActor
final class SplitWatchers {
    var onLearned: ((String) -> Void)? {
        didSet { for watcher in watchers.values { watcher.onLearned = onLearned } }
    }
    var onHelpEvent: ((HelpEvent) -> Void)? {
        didSet { for watcher in watchers.values { watcher.onHelpEvent = onHelpEvent } }
    }
    /// Fired when an automatic join tiles a single newly opened/restored app into a display.
    var onAutoTiled: ((_ bundleID: String, _ appName: String, _ undoMarker: Int) -> Void)?
    /// Fired when automatic tiling (join, gap fill, solo restore, startup restore, or neighbour reflow) lands windows,
    /// so Restore My Desk vouches for their new frames.
    var onAutoMoved: (([OpenWindow.Identity: CGRect]) -> Void)?

    let windows: WindowService
    let displays: DisplayService
    let model: SettingsModel
    /// The native checks replace this, so someone using the Mac meanwhile doesn't hold them up.
    static var anyMouseButtonDown: () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    var mouseDown = SplitWatchers.anyMouseButtonDown
    // A solo observer is deliberately outside the tiled cohorts used by join, resume and close.
    var soloObservers: [String: SplitWatcher] = [:]
    var lastSoloMove: SoloMove?
    var lastLayoutSettings: TesseraSettings
    /// Keyed by `DisplayID.storageKey`.
    private(set) var watchers: [String: SplitWatcher] = [:]
    private(set) var ownMoves = 0
    /// Moves of Tessera's own begun so far: a wait that sees windows move tells them from a hand change by it.
    private(set) var ownMoveCount = 0
    var pendingArm: Task<Void, Never>?
    /// The re-arm still to finish covers every display, not only the ones the focus was on.
    var armsEveryDisplay = false
    var lastFocus: (window: WindowRef, display: String)?
    /// When each display's windows were last read to be watched, by `DisplayID.storageKey`.
    var lastScans: [String: ContinuousClock.Instant] = [:]
    /// The native checks replace this: their windows aren't the ones on this Mac.
    static var focusedWindow: @MainActor (WindowService) async -> WindowRef? = { @MainActor in await $0.frontmostWindow() }
    /// See `mouseReleased(on:ticket:)`, by `DisplayID.storageKey`.
    var mouseWaits: [String: MouseWait] = [:]
    /// Covering the space a closed window left (see `fillSoon`), keyed by `DisplayID.storageKey`.
    var pendingFills: [String: Task<Void, Never>] = [:]
    var fillIDs: [String: UUID] = [:]
    var fillGroups: [String: [(window: WindowRef, frame: CGRect)]] = [:]
    /// See `stopMovingFills`.
    var movingFills: [SplitWorkspaceStore.Key: MovingFill] = [:], stoppedFills: [SplitWorkspaceStore.Key: MovingFill] = [:]
    /// Tiling a newly opened window in (see `joinSoon`), one look per app, so another app's activation never cuts a
    /// look short.
    var pendingJoins: [pid_t: Task<Void, Never>] = [:]
    var pendingJoinIDs: [pid_t: UUID] = [:]
    struct ReopenCheck {
        let id: UUID
        var announced: Set<CGWindowID> = []
    }
    var pendingReopenChecks: [pid_t: ReopenCheck] = [:]
    /// Pending new windows awaiting off-main display-key pruning after a layout epoch change, keyed to the moved displays.
    var pendingStaleNewWindows: [pid_t: [CGWindowID: Set<String>]] = [:]
    /// Preserve display restrictions across replacement requests after CG resolves where to look.
    var supersededNewWindows: [pid_t: [CGWindowID: Set<String>]] = [:]
    /// Off-main display-key lookup for stale newcomer pruning; overridable in isolated reliability checks.
    var locateDisplayKeys: @Sendable (Set<CGWindowID>, WindowTopology) async -> [CGWindowID: String] = { ids, topology in
        await SplitWatchers.displayKeys(of: ids, in: topology)
    }
    /// Apps whose launch or restored window a look in `pendingJoins` is still waiting for, so their own activation
    /// doesn't replace that look.
    var firstWindowLooks: Set<pid_t> = []
    /// The looks among them started by a launch: every window the app shows during one is new.
    var launchLooks: Set<pid_t> = []
    /// The Space and layout each pending look began on.
    var lookOrigins: [pid_t: WindowMutationContext.Ticket] = [:]
    /// Creation events can replace the same app's queued look; every unprocessed newcomer must survive replacement.
    var pendingNewWindows: [pid_t: Set<CGWindowID>] = [:]
    /// When each app was last unhidden: its windows reappearing are not new windows joining.
    var unhidden: [pid_t: Date] = [:]
    /// Groups last arranged by Tile Evenly: a re-arm keeps them from learning, so the stored split survives.
    var noLearn: Set<SplitKey> = []
    /// See `LearningState`. Numbers are never reused, so an undone choice can't be taken for a later one.
    var learningChoices: [SplitKey: Int] = [:]
    private var lastLearningChoice = 0
    /// Minimised out of a group whose space the rest covered; tiled back in when restored (see `joinSoon`).
    let minimisedWindows = MinimisedWindows()
    /// By bundle ID: an app whose window closed out of a group whose space the rest covered, with the windows it left
    /// and their display. Relaunched, its window joins them again, even when only one is left (a lone window isn't
    /// watched, so `splitNewWindowScope`'s tiled displays would miss it).
    var closedOutOf: [String: [String: [WindowRef]]] {
        get { workspaceStore.closedContexts(active: scopedWorkspaceKeys()) }
        set { workspaceStore.replaceClosedContexts(newValue, active: scopedWorkspaceKeys()) }
    }
    let workspaceStore = SplitWorkspaceStore()
    var activeWorkspaceKeys: [String: SplitWorkspaceStore.Key] = [:]
    var watchedDisplays: [String: DisplayContext] = [:]
    var pendingResumes: [String: Task<Void, Never>] = [:]
    var resumeIDs: [String: UUID] = [:]
    var startupRestore: Task<Void, Never>?
    var pendingUnpause: Task<Void, Never>?
    var convergenceTask: Task<Void, Never>?
    var convergenceID: UUID?
    let lifecycle: WindowLifecycleMonitor
    let probe: ProcessProbe
    var presenceTracker = WindowPresenceTracker()

    let lifecycleLog = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "split-lifecycle")
    let decisionLog = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "split-decision")
    /// Watched windows seen off screen while their app still answers for them (a window closed by ordering it out),
    /// by consecutive checks.
    private var offScreenChecks: [CGWindowID: Int] = [:]
    var missingAttempts: [String: Int] = [:]
    var lifecycleTimer: Timer?
    var attendance = Attendance.live
    var pendingObserves: [pid_t: Task<Void, Never>] = [:]
    var pendingObserveIDs: [pid_t: UUID] = [:]
    private final class ObserverTeardownBox: @unchecked Sendable {
        let entries: [(NotificationCenter, NSObjectProtocol)]
        init(_ entries: [(NotificationCenter, NSObjectProtocol)]) { self.entries = entries }
        @MainActor func removeAll() { for (center, token) in entries { center.removeObserver(token) } }
    }
    let notificationTokens = OSAllocatedUnfairLock<[(NotificationCenter, NSObjectProtocol)]>(uncheckedState: [])
    var reconciliation: Task<Void, Never>?
    var pendingContextRefresh: Task<Void, Never>?
    var pendingContextSpaceChange = false
    var onSpaceChange: (() -> Void)?
    /// Something may have moved a window: an app came to the front, or one of Tessera's own moves ended.
    var onActivity: (() -> Void)?
    var arming = 0
    private var nextReconciliation: [String: ContinuousClock.Instant] = [:]

    init(windows: WindowService, displays: DisplayService, model: SettingsModel,
         lifecycle: WindowLifecycleMonitor = WindowLifecycleMonitor(),
         probe: ProcessProbe = .live) {
        self.lifecycle = lifecycle
        self.probe = probe
        self.windows = windows
        self.displays = displays
        self.model = model
        self.lastLayoutSettings = model.settings
        lifecycle.captureCreationContext = { [windows] in windows.mutationContext.snapshot() }
        lifecycle.onCreated = { [weak self] pid, id, origin in
            guard let self, self.model.settings.learnSplits else { return }
            self.joinSoon(pid: pid, launched: false, windowCreated: true, createdWindowID: id, creationOrigin: origin)
        }
        lifecycle.onFocusChanged = { [weak self] pid in
            guard let self, self.model.settings.learnSplits else { return }
            self.joinSoon(pid: pid, launched: false, focusChanged: true)
            self.armFocusedSoon()
        }
        connectNotifications()
        connectReturnNotifications()
    }

    deinit {
        let entries = notificationTokens.withLockUnchecked { list -> [(NotificationCenter, NSObjectProtocol)] in
            defer { list = [] }
            return list
        }
        guard !entries.isEmpty else { return }
        let box = ObserverTeardownBox(entries)
        if Thread.isMainThread { MainActor.assumeIsolated { box.removeAll() } }
        else { Task { @MainActor in box.removeAll() } }
    }

    func recordNotification(_ token: NSObjectProtocol, on center: NotificationCenter) {
        notificationTokens.withLockUnchecked { $0.append((center, token)) }
    }

    func noteAutoMoved(_ group: ManagedWindowGroup) {
        guard let onAutoMoved else { return }
        var moved: [OpenWindow.Identity: CGRect] = [:]
        for entry in group {
            if let id = entry.window.windowID { moved[.init(pid: entry.window.pid, windowID: id)] = entry.frame }
        }
        if !moved.isEmpty { onAutoMoved(moved) }
    }

    /// Watches `group` on `display`, replacing that display's watch. `learns` false reflows neighbours but never saves
    /// the arrangement as a split (Tile Evenly); nil keeps whatever the group's last Tile or Remember Split chose.
    @discardableResult
    func watch(_ group: [(window: WindowRef, frame: CGRect)], display: DisplayContext, learns: Bool? = nil) -> Bool {
        ensureLifecycleTimer()
        guard rememberWorkspace(group, display: display) else { return false }
        stopSolo(on: display.id.storageKey)
        nextReconciliation[display.id.storageKey] = nil
        missingAttempts[display.id.storageKey] = nil
        lifecycle.remember(group.map(\.window))
        let key = SplitKey(group, on: display)
        if let learns { setLearning(learns, for: key) }
        let effectiveLearns = !noLearn.contains(key)
        let watcher = watcher(for: display)
        if watcher.watches(group) { watcher.updateBaseline(group, learns: effectiveLearns) }
        else { watcher.watch(group, display: display, learns: effectiveLearns) }
        return true
    }

    func setLearning(_ learns: Bool, for key: SplitKey) {
        lastLearningChoice += 1
        learningChoices[key] = lastLearningChoice
        if learningChoices.count > 256 {
            let connected = Set(displays.displays.map(\.id.storageKey))
            learningChoices = learningChoices.filter { connected.contains($0.key.display) }
            if learningChoices.count > 256 {
                let keep = Set(learningChoices.sorted { $0.value > $1.value }.prefix(128).map(\.key))
                learningChoices = learningChoices.filter { keep.contains($0.key) }
            }
        }
        if learns { noLearn.remove(key) } else { noLearn.insert(key) }
        if let observer = soloObservers[key.display], observer.key == key, observer.learns != learns {
            observer.cancelAdjustment()
            observer.learns = learns
        }
    }

    func save(_ found: [(window: WindowRef, frame: CGRect)], display: DisplayContext)
        -> Result<(key: SplitKey, changed: Bool), SplitRejection> {
        watcher(for: display).save(found, display: display)
    }

    /// Stops every display's watch, lifecycle observers, timers and any pending re-arm.
    func stop() {
        pendingContextRefresh?.cancel()
        pendingContextRefresh = nil
        pendingContextSpaceChange = false
        convergenceTask?.cancel(); convergenceTask = nil; convergenceID = nil
        startupRestore?.cancel()
        startupRestore = nil
        stopMouseWaits()
        lifecycleTimer?.invalidate()
        lifecycleTimer = nil
        for task in pendingObserves.values { task.cancel() }
        pendingObserves = [:]
        pendingObserveIDs = [:]
        lifecycle.stop()
        presenceTracker.reset()
        workspaceStore.removeAll()
        activeWorkspaceKeys = [:]
        watchedDisplays = [:]
        movingFills = [:]
        stoppedFills = [:]
        minimisedWindows.forgetAll()
        cancelPendingWork()
        for watcher in watchers.values { watcher.stop() }
        stopSoloObservers()
        lastSoloMove = nil
    }

    /// Undo cancels queued layout work while keeping lifecycle notifications subscribed. Looks for new windows can
    /// stay (`includingLooks` false): each one checks its own display's layout epoch and topology before it moves.
    func cancelPendingWork(includingLooks: Bool = true) {
        for task in pendingResumes.values { task.cancel() }
        pendingResumes = [:]
        resumeIDs = [:]
        nextReconciliation = [:]
        missingAttempts = [:]
        for watcher in watchers.values { watcher.cancelAdjustment() }
        for watcher in soloObservers.values { watcher.cancelAdjustment() }
        reconciliation?.cancel()
        reconciliation = nil
        pendingArm?.cancel()
        pendingArm = nil
        armsEveryDisplay = false
        for task in pendingFills.values { task.cancel() }
        pendingFills = [:]
        fillIDs = [:]
        fillGroups = [:]
        offScreenChecks = [:]
        guard includingLooks else { return }
        for task in pendingJoins.values { task.cancel() }
        pendingJoins = [:]
        pendingJoinIDs = [:]
        pendingReopenChecks = [:]
        pendingStaleNewWindows = [:]
        supersededNewWindows = [:]
        firstWindowLooks = []
        launchLooks = []
        lookOrigins = [:]
        pendingNewWindows = [:]
    }

    /// See `SplitWatcher.beginOwnMove`. Every display hears it: a move can cross displays.
    func beginOwnMove() {
        ownMoves += 1
        ownMoveCount += 1
        pendingArm?.cancel()
        for watcher in watchers.values { watcher.beginOwnMove() }
        for watcher in soloObservers.values {
            watcher.cancelAdjustment()
            watcher.beginOwnMove()
        }
    }

    func endOwnMove() {
        assert(ownMoves > 0, "unbalanced SplitWatchers.endOwnMove()")
        ownMoves = max(0, ownMoves - 1)
        for watcher in watchers.values { watcher.endOwnMove() }
        for watcher in soloObservers.values { watcher.endOwnMove() }
        if ownMoves == 0 { armSoon() }
    }

    func checkMissingWindows(rows supplied: [[String: Any]]? = nil) {
        guard model.settings.learnSplits, Permissions.isAccessibilityTrusted else { return }
        lifecycle.reconcileKnownWindowsIfNeeded()
        guard ownMoves == 0, arming == 0, reconciliation == nil else { return }
        if !mouseDown(), displays.displays.contains(where: { scanOverdue($0.id.storageKey) }) { armFocusedSoon() }
        retryPendingRecoveries()
        let groups = watchers.values.filter { watcher in
            guard !watcher.watched.isEmpty,
                  !watcher.isReservingMinimised,
                  !watcher.watched.contains(where: { model.settings.tilingExcludedBundleIDs.contains($0.bundleID ?? "") }),
                  (watcher.key.flatMap { nextReconciliation[$0.display] } ?? .now) <= .now else { return false }
            if let display = watcher.key?.display,
               let origin = activeWorkspaceKeys[display],
               workspaceStore[origin]?.focusPaused == true {
                return false
            }
            return true
        }.map { ($0, $0.watched, $0.revision) }
        let needsPresence = model.settings.splitTilesNewWindow
            && (lifecycle.needsPresenceFallback || NSWorkspace.shared.runningApplications.contains { app in
                app.activationPolicy == .regular && !app.isHidden && app.bundleIdentifier != "com.apple.finder"
                    && app.processIdentifier != ProcessInfo.processInfo.processIdentifier
                    && !model.settings.tilingExcludedBundleIDs.contains(app.bundleIdentifier ?? "")
            })
        let blocked = activeWorkspaceKeys.values.contains { workspaceStore[$0]?.obstructedClose != nil }
        guard !groups.isEmpty || needsPresence || blocked else { return }
        let rows = supplied ?? CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        // An empty list is the window server not answering (fast user switching), not every window closing.
        guard !rows.isEmpty else { return }
        recordOnScreenPresence(rows: rows)
        let visible = Set(rows.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
        if blocked { checkObstructions(rows: rows) }
        guard !groups.isEmpty else { return }
        rememberBackgroundWindows(rows)
        // "Twice running": a window seen again, or no longer watched, starts over.
        let watchedIDs = Set(watchers.values.flatMap { $0.watched.compactMap(\.windowID) })
        offScreenChecks = offScreenChecks.filter { watchedIDs.contains($0.key) && !visible.contains($0.key) }
        guard groups.contains(where: { $0.1.contains { $0.windowID.map { !visible.contains($0) } ?? false } }) else { return }
        // Sampled only once a watched window has gone missing: this runs every second on the main thread.
        let ticket = windows.mutationContext.capture()
        reconciliation = Task { [weak self] in
            defer { if !Task.isCancelled { self?.reconciliation = nil } }
            await WindowMutationScope.$ticket.withValue(ticket) {
                guard let self else { return }
                for (watcher, observed, revision) in groups {
                    var removed: [Bool] = []
                    var protectedMinimised: [WindowRef] = []
                    var orderedOut: [CGWindowID] = []
                    var awaitingSecondCheck = false
                    for window in observed where window.windowID.map({ !visible.contains($0) }) == true {
                        if let kind = await self.windows.removalKind(of: window) {
                            if kind, !self.model.settings.minimiseFillsGap {
                                protectedMinimised.append(window)
                            } else {
                                removed.append(kind)
                            }
                        } else if let id = window.windowID, NSRunningApplication(processIdentifier: window.pid)?.isHidden == false {
                            // Neither destroyed nor minimised, its app not hidden, and still off screen on a second
                            // check: closed by ordering out (Slack, WhatsApp). It left the group like any closed window.
                            let checks = self.offScreenChecks[id, default: 0] + 1
                            self.offScreenChecks[id] = checks
                            if checks == 1 {
                                awaitingSecondCheck = true
                            } else if await self.windows.isOrderedOut(window) {
                                // Its app must no longer list it either: Stage Manager and Mission Control take windows
                                // off screen without closing them.
                                removed.append(false)
                                orderedOut.append(id)
                                self.offScreenChecks[id] = nil
                            }
                        }
                    }
                    // Still this group, this Space, nothing of Tessera's moving: otherwise the confirmation is void.
                    let stands = !Task.isCancelled && self.ownMoves == 0 && watcher.revision == revision && watcher.watched == observed
                        && !observed.contains(where: { self.model.settings.tilingExcludedBundleIDs.contains($0.bundleID ?? "") })
                        && (watcher.key?.display).map { self.windows.mutationContext.isCurrent(ticket, on: [$0], refreshSpaces: true) } == true
                    // Marked closed only now, so nothing reads "closed" for a confirmation that did not stand.
                    if stands, !orderedOut.isEmpty { await self.windows.markOrderedOut(orderedOut) }
                    guard !Task.isCancelled, self.ownMoves == 0 else { return }
                    guard !observed.contains(where: { self.model.settings.tilingExcludedBundleIDs.contains($0.bundleID ?? "") }) else { continue }
                    guard let displayKey = watcher.key?.display,
                          self.windows.mutationContext.isCurrent(ticket, on: [displayKey], refreshSpaces: true) else { continue }
                    if watcher.revision == revision, watcher.watched == observed {
                        if !protectedMinimised.isEmpty {
                            await self.reserveMembers(protectedMinimised, on: displayKey, minimised: true)
                        }
                        guard !Task.isCancelled, self.ownMoves == 0,
                              watcher.revision == revision, watcher.watched == observed,
                              self.windows.mutationContext.isCurrent(ticket, on: [displayKey], refreshSpaces: true) else { continue }
                        if !removed.isEmpty {
                            self.lifecycleLog.notice("Reconciled window removal from WindowServer state")
                            watcher.closed(minimised: removed.allSatisfy { $0 })
                        } else if !protectedMinimised.isEmpty {
                            self.armSoon()
                        } else if let key = watcher.key, !awaitingSecondCheck {
                            // Unknown/hung windows retain membership without repeated AX traffic every second.
                            // Authoritative AX and Workspace events still act immediately.
                            self.nextReconciliation[key.display] = .now + .seconds(5)
                        }
                    }
                }
            }
        }
    }

    func retireWatcher(_ key: String) {
        stopSolo(on: key)
        watchers.removeValue(forKey: key)?.stop()
        watchedDisplays[key] = nil
        activeWorkspaceKeys[key] = nil
    }

    private func watcher(for display: DisplayContext) -> SplitWatcher {
        let id = display.id.storageKey
        if let existing = watchers[id] { return existing }
        let watcher = SplitWatcher(windows: windows, displays: displays, model: model)
        watcher.onLearned = onLearned
        watcher.onHelpEvent = onHelpEvent
        // A window joined, left or closed: watch whatever the display holds now.
        watcher.onEnded = { [weak self] in self?.armSoon() }
        watcher.onReflowBegan = { [weak self] in self?.beginOwnMove() }
        watcher.onReflowEnded = { [weak self] in self?.endOwnMove() }
        watcher.onReflowMoved = { [weak self] in self?.noteAutoMoved($0) }
        watcher.onWindowClosed = { [weak self] group, displayKey, minimised, baselineAt in
            self?.fillSoon(group, displayKey: displayKey, minimised: minimised, baselineAt: baselineAt)
        }
        watcher.onReserveMinimised = { [weak self] refs, displayKey in
            await self?.reserveMembers(refs, on: displayKey, minimised: true)
        }
        watcher.onHandBegan = { [weak self] in self?.handAdjusted(display.id.storageKey) }
        watcher.reservedFrames = { [weak self] in
            guard let self, let key = self.activeWorkspaceKeys[id], let record = self.workspaceStore[key],
                  !record.reserved.isEmpty else { return [] }
            let ticket = WindowMutationScope.ticket ?? self.windows.mutationContext.capture()
            return record.project(record.reserved, into: ticket.topology).map(\.frame)
        }
        watcher.onManualDeparture = { [weak self] in self?.relinquish([display.id.storageKey], windows: []) }
        // Moves already in flight count for the new watcher too; `endOwnMove` balances them.
        for _ in 0..<ownMoves { watcher.beginOwnMove() }
        // Created after the moves that called for it: their late notifications still count as Tessera's.
        watcher.beginOwnMove()
        watcher.endOwnMove()
        watchers[id] = watcher
        return watcher
    }
}
