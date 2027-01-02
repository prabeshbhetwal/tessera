import AppKit
import ApplicationServices
import os
import TesseraCore

/// A target window. AXUIElement is an immutable CF reference, safe to pass between actors.
struct WindowRef: @unchecked Sendable, Equatable {
    let element: AXUIElement
    let pid: pid_t
    let windowID: CGWindowID?
    let bundleID: String?
}

enum ApplyResult: Sendable, Equatable {
    case applied(CGRect)
    /// Landed, but the app kept a different size (a minimum size, or it refuses resizing). Still an undoable move.
    case constrained(CGRect)
    /// A newer move of the same window took over mid-glide; that move does the final write and records undo.
    case superseded
    case failed(String)

    /// How it went, without the reason: that can name an app.
    var diagnosticOutcome: DiagnosticOutcome {
        switch self {
        case .applied, .constrained: .done
        case .superseded: .superseded
        case .failed: .refused
        }
    }
}

/// Owns window mutation and Undo state. Independent AX writes and visibility scans run on bounded queues.
actor WindowService {
    typealias UndoKey = WindowUndoHistory.Key

    static let timeout: Float = 0.3
    static let frameInterval: Duration = .milliseconds(16)
    static let changedMessage = "Display or Space changed; try again"
    /// `changedMessage`, when what changed is that a newer command or Undo took the display (`isOvertaken`).
    static let overtakenMessage = "A newer command took over the window"

    /// Display topology and Space versions, shared with the producers that queue moves (see `WindowMutationScope`).
    nonisolated let mutationContext: WindowMutationContext
    /// The AX boundary. The defaults talk to the real windows; the native checks in `scripts/` inject fixtures.
    let readFrame: @Sendable (WindowRef) -> CGRect?
    let writeOverride: (@Sendable (CGRect, WindowRef, Bool) -> Bool)?
    let visibleOverride: (@Sendable (CGRect, CGFloat, Set<String>, [WindowRef]) -> [(window: WindowRef, frame: CGRect)])?
    let coveredWindowsOverride: (@Sendable (CGRect, CGFloat, Set<String>, [WindowRef]) -> [(window: WindowRef, frame: CGRect)])?
    let unreadOverride: (@Sendable () -> [CGRect])?
    nonisolated var hasVisibleOverride: Bool { visibleOverride != nil }
    let removalOverride: (@Sendable (WindowRef) -> Bool?)?
    private let fullscreen: @Sendable (WindowRef) -> Bool?
    /// The window server's list of what is on screen, for `windowsInSight`.
    nonisolated let windowRows: @Sendable () -> [[String: Any]]
    /// The same with windows that aren't on screen, for `readWindowServer`.
    let allWindowRows: @Sendable () -> [[String: Any]]
    nonisolated let facts: WindowFacts
    nonisolated let moves = MoveCount()
    let enhancedUI: EnhancedUI

    init(readFrame: @escaping @Sendable (WindowRef) -> CGRect? = { AX.frame($0.element) },
         writeFrame: (@Sendable (CGRect, WindowRef, Bool) -> Bool)? = nil,
         visibleWindows: (@Sendable (CGRect, CGFloat, Set<String>, [WindowRef]) -> [(window: WindowRef, frame: CGRect)])? = nil,
         coveredWindows: (@Sendable (CGRect, CGFloat, Set<String>, [WindowRef]) -> [(window: WindowRef, frame: CGRect)])? = nil,
         removalKind: (@Sendable (WindowRef) -> Bool?)? = nil,
         unreadWindows: (@Sendable () -> [CGRect])? = nil,
         windowRows: @escaping @Sendable () -> [[String: Any]] = {
             CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
         },
         allWindowRows: @escaping @Sendable () -> [[String: Any]] = {
             CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
         },
         facts: WindowFacts = WindowFacts(),
         mutationContext: WindowMutationContext = WindowMutationContext(),
         fullscreen: (@Sendable (WindowRef) -> Bool?)? = nil,
         enhancedUI: EnhancedUI? = nil) {
        self.readFrame = readFrame
        writeOverride = writeFrame
        visibleOverride = visibleWindows
        coveredWindowsOverride = coveredWindows
        removalOverride = removalKind
        unreadOverride = unreadWindows
        self.windowRows = windowRows
        self.allWindowRows = allWindowRows
        self.facts = facts
        self.mutationContext = mutationContext
        self.fullscreen = fullscreen ?? { [live = writeFrame == nil] in live ? AX.isFullScreen($0.element) : false }
        self.enhancedUI = enhancedUI ?? (writeFrame == nil ? .live : .off)
    }

    var undo = WindowUndoHistory()
    var redo = RedoSteps(limit: WindowUndoHistory.maxSteps)
    var unfinishedRedo: UnfinishedRedo?
    var undoReports = UndoReports()
    /// Verified landings, so a close that arrives before a watch refreshes its baseline still knows where a window was.
    /// Windows confirmed closed by ordering out (`markOrderedOut`), keyed to the monotonic generation when marked,
    /// until a scan started after that mark sees them back on screen (or their app quits).
    var orderedOut: [CGWindowID: UInt64] = [:]
    var orderedOutGeneration: UInt64 = 0
    var placements: [UndoKey: (placement: WindowPlacementSnapshot, at: ContinuousClock.Instant)] = [:]
    /// The sizes windows have refused and taken, for the snap preview (`WindowService+SizeLimits.swift`).
    var sizes = WindowSizeHistory()
    /// The generation of each window's latest move or Undo while it runs, so a glide still running gives way to the newer
    /// move. Generations come from one monotonic counter, so a value never repeats after a reset.
    var generations: [UndoKey: Int] = [:]
    var writePermits: [UndoKey: FrameWritePermit] = [:]
    private(set) var nextGeneration = 0
    /// Where each moving window started, so a move that takes over mid-glide (or mid re-check) records undo from
    /// the real starting frame, not from mid-air.
    var glideStart: [UndoKey: RestingFrame] = [:]
    /// Moves not yet recorded for undo (gliding, or waiting to re-check a write), so ⌃⌥Z can stop and reverse them.
    var inFlight: [UndoKey: (window: WindowRef, resting: RestingFrame, goal: CGRect, batch: Int?, generation: Int, order: Int)] = [:]
    /// Batches handed out and not yet merged, with the order they started in (see `WindowUndoHistory.Step.order`),
    /// and those of them Undo cancelled midway.
    var batchOrders: [Int: Int] = [:]
    var cancelledBatches: Set<Int> = []
    var pendingGroupCommits: [Int: (keys: Set<UndoKey>, commit: WindowGroupCommit)] = [:]
    /// Reference-counted `AXEnhancedUserInterface` suppressions per PID so concurrent glides on the same app
    /// (e.g., two Chrome/Electron windows) never re-enable Enhanced UI while a sibling window is still moving.
    var enhancedUISuppressions: [pid_t: (count: Int, wasEnabled: OSAllocatedUnfairLock<Bool>)] = [:]

    private static let frontmostQueue = DispatchQueue(label: "com.prabeshbhetwal.Tessera.ax-frontmost", qos: .userInteractive)

    nonisolated func frontmostWindow() async -> WindowRef? {
        await withCheckedContinuation { continuation in
            Self.frontmostQueue.async {
                // Never our own windows: AX calls on our own pid run in-process on this (non-main) thread and
                // AppKit traps "Must only be used from the main thread" inside NSWindow.setFrame → crash.
                guard let pid = Self.frontmostPID(), pid != ProcessInfo.processInfo.processIdentifier else {
                    continuation.resume(returning: nil)
                    return
                }
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, Self.timeout)
                guard let window = AX.element(app, kAXFocusedWindowAttribute) ?? AX.element(app, kAXMainWindowAttribute) else {
                    continuation.resume(returning: nil)
                    return
                }
                AXUIElementSetMessagingTimeout(window, Self.timeout)
                continuation.resume(returning: WindowRef(
                    element: window,
                    pid: pid,
                    windowID: SPI.windowID(of: window),
                    bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                ))
            }
        }
    }

    /// Current frame in AppKit coordinates.
    func frame(of window: WindowRef) -> CGRect? {
        AXUIElementSetMessagingTimeout(window.element, Self.timeout)
        // CG keeps the primary height readable off the main actor.
        let primaryHeight = (WindowMutationScope.ticket ?? mutationContext.capture()).topology.primaryHeight
        return readFrame(window).map { CoordinateSpace.fromAX($0, primaryHeight: primaryHeight) }
    }

    /// `duration` > 0 glides the window there first (time-based, so a slow app just gets fewer frames). The undo step
    /// is tagged `batch` (see `newBatch`). A display or Space change on the displays involved stops the move at the
    /// next write: the producer's ticket (`WindowMutationScope`) no longer matches.
    func apply(_ target: CGRect, to window: WindowRef, primaryHeight: CGFloat, crossingDisplays: Bool,
               duration: Double = 0, batch: Int? = nil, expectedFrame: CGRect? = nil,
               destinationKey: String? = nil, requiringBatchOwnership: Bool = false,
               receipt: OSAllocatedUnfairLock<MoveReceipt>? = nil) async -> ApplyResult {
        // Undo already took this batch back; its remaining moves must not land after it.
        if let batch, cancelledBatches.contains(batch) {
            undoReports.taken[Self.key(for: window)] = (Date(), undoReports.stopped[batch] ?? true)
            return .superseded
        }
        guard !Task.isCancelled else { return .superseded }
        let ticket = WindowMutationScope.ticket ?? mutationContext.capture()
        guard mutationContext.isCurrent(ticket, on: [], refreshSpaces: true) else { return .failed(Self.changedMessage) }
        let element = window.element
        AXUIElementSetMessagingTimeout(element, Self.timeout)
        let key = Self.key(for: window)
        let topology = ticket.topology, quits = sizes.quits
        let drag = WindowMutationScope.handDrag.flatMap { $0.window == window ? $0 : nil }
        // A target-only fallback still belongs to the drop. If the user picked the
        // window up again during preflight, the original drop no longer owns it.
        let expectedFrame = expectedFrame ?? drag?.now
        let goal = CoordinateSpace.toAX(target, primaryHeight: primaryHeight)
        let reachable = (AX.isUsableFrame(goal) ? topology.key(containing: goal) : nil)
            .flatMap { destinationKey == nil || destinationKey == $0 ? $0 : nil }
        if requiringBatchOwnership, batch.map({ undo.latestMoveBelongs(to: $0, for: key) }) != true {
            return .superseded
        }

        var claimed: MoveClaim?
        defer { if let claimed { endMove(key, claimed) } }
        // Retain the starting frame if the app only applied part of a write, or stopped reporting a frame afterward.
        var attemptedWrite = false
        var involved = Set([reachable].compactMap { $0 })
        func isValid(on displays: Set<String>, refresh: Bool = false) -> Bool {
            !Task.isCancelled && !(batch.map { cancelledBatches.contains($0) } ?? false)
                && mutationContext.isCurrent(ticket, on: displays, refreshSpaces: refresh)
        }
        func failed(_ reason: String) -> ApplyResult {
            guard let claimed else { return .failed(reason) }
            let observed = readFrame(window).flatMap { AX.isUsableFrame($0) ? $0 : nil }
            // The drag itself left the window where it is, so on its own it is nothing to undo.
            let dropped = batch == nil ? drag.map { CoordinateSpace.toAX($0.now, primaryHeight: primaryHeight) } : nil
            if let before = claimed.resting.value, observed.map({ !Self.matches($0, dropped ?? before.frame) }) ?? attemptedWrite {
                record(before, of: window, batch: batch, order: claimed.order)
                if let observed, isValid(on: involved, refresh: true) { rememberPlacement(observed, of: window, from: before.frame) }
            }
            return .failed(reason)
        }
        /// The ticket no longer holds: a newer command took the display, or the display or Space itself changed.
        func stopped() -> ApplyResult { failed(stoppedMessage(ticket, on: involved)) }

        let current: CGRect?, isFullScreen: Bool?
        if let start = glideStart[key] {
            // Another move or an Undo is still writing. Take the window over now, then read it on its app's lane, after
            // the request already there: a slow app keeps only this move waiting. A correction never takes over.
            guard expectedFrame == nil else { return .superseded }
            guard reachable != nil, isValid(on: involved) else { return stopped() }
            let takeover = beginMove(of: window, from: start, to: goal, batch: batch)
            claimed = takeover
            attemptedWrite = true
            (current, isFullScreen) = await FrameWriteLane.run(for: window.pid) { [readFrame, fullscreen] in
                (readFrame(window), fullscreen(window))
            }
            guard generations[key] == takeover.generation else { return .superseded }
        } else {
            current = readFrame(window)
            isFullScreen = fullscreen(window)
        }
        guard let now = current, AX.isUsableFrame(now), let isFullScreen else { return failed(Self.unreadableMessage) }
        let resting = claimed?.resting ?? RestingFrame()
        if let drag { resting.found(CoordinateSpace.toAX(drag.before, primaryHeight: primaryHeight), in: topology) }
        let before = resting.found(now, in: topology)
        // A full-screen window accepts a write and stays put: refuse before writing, with nothing to undo.
        guard !isFullScreen else { return failed(Self.fullScreenMessage) }

        guard let destination = reachable else { return failed(Self.changedMessage) }
        let source = topology.key(containing: now)
        let crossDisplay = crossingDisplays || source != destination
        if let source { involved.insert(source) }
        let displayKeys = involved
        let valid = { isValid(on: displayKeys) }
        guard valid() else { return stopped() }

        // A grouped correction owns only the frame it observed. Check here, in the same actor turn
        // as claiming the window, so a newer move cannot slip between validation and the write.
        if let expectedFrame {
            let actual = CoordinateSpace.fromAX(now, primaryHeight: primaryHeight)
            guard Self.matches(actual, expectedFrame) else { return .superseded }
            // A window the hand dropped exactly on its goal still has to leave an undo step: back to before the drag.
            if Self.matches(actual, target), drag == nil { return .applied(actual) }
        }
        if now == goal, claimed == nil, drag == nil {
            invalidateGroupCommits(for: key)
            rememberPlacement(now, of: window, from: now)
            return .applied(target)
        }
        let claim = claimed ?? beginMove(of: window, from: resting, to: goal, batch: batch)
        claimed = claim
        let (generation, permit) = (claim.generation, claim.permit)
        let first = WindowMutationScope.handPause.map { FirstWrite(mouseHeld: $0.holdsFirstWrite) }
        beginSuppressingEnhancedUI(pid: window.pid)
        defer { endSuppressingEnhancedUI(pid: window.pid) }
        if duration > 0, now != goal {
            attemptedWrite = true
            // False when a newer move or Undo took over mid-flight; that one does the final write and records undo.
            guard await glide(window, from: now, to: goal, duration: duration, key: key, generation: generation,
                              permit: permit, ticket: ticket, displayKeys: displayKeys, first: first, valid: valid) else {
                if first?.wasHeld == true { return .heldByMouse }
                return generations[key] == generation ? stopped() : .superseded
            }
        }

        // Some apps apply a frame a beat late. Give them time to settle and read before asking again.
        var readBack: CGRect?
        var previousMismatch: CGRect?
        for attempt in 0..<3 {
            guard valid(), mutationContext.isCurrent(ticket, on: displayKeys, refreshSpaces: true) else {
                return stopped()
            }
            let error = await writeFrameAsync(goal, on: window, crossingDisplays: crossDisplay, permit: permit,
                                              ticket: ticket, displayKeys: displayKeys, first: first)
            guard generations[key] == generation else { return .superseded }
            if first?.wasHeld == true { return .heldByMouse }
            attemptedWrite = true
            guard valid() else { return stopped() }
            if let error { return failed(Self.unmovableReason(of: element) ?? Self.reason(for: error)) }
            readBack = readFrame(window).flatMap { AX.isUsableFrame($0) ? $0 : nil }
            guard let landed = readBack, !Self.matches(landed, goal), attempt < 2 else { break }
            if attempt == 0, writeOverride == nil, let reason = Self.unmovableReason(of: element) { return failed(reason) }
            let atGoal = abs(landed.minX - goal.minX) <= 2 && abs(landed.minY - goal.minY) <= 2
            if atGoal, let previousMismatch, Self.matches(landed, previousMismatch) { break }
            previousMismatch = landed
            do { try await Task.sleep(for: .milliseconds(40)) } catch {
                return generations[key] == generation ? stopped() : .superseded
            }
            guard generations[key] == generation else { return .superseded }
            guard valid() else { return stopped() }
            if let settled = readFrame(window), AX.isUsableFrame(settled) {
                readBack = settled
                if Self.matches(settled, goal) { break }
            }
        }
        guard var actual = readBack else { return failed(Self.unreadableMessage) }

        // A size-constrained window is re-anchored to the targeted edges within the display's usable bounds.
        let bounds = topology.displays.first { $0.key == destination }?.visibleBounds ?? Self.displayBounds(for: goal)
        var anchored = WindowRecovery.anchoredOrigin(goal: goal, size: actual.size, display: bounds)
        if abs(actual.width - goal.width) > 1 || abs(actual.height - goal.height) > 1,
           abs(anchored.x - actual.origin.x) > 1 || abs(anchored.y - actual.origin.y) > 1 {
            guard valid() else { return stopped() }
            let error = await writeFrameAsync(CGRect(origin: anchored, size: actual.size), on: window,
                                              crossingDisplays: false, positionOnly: true, permit: permit,
                                              ticket: ticket, displayKeys: displayKeys)
            guard generations[key] == generation else { return .superseded }
            if error == nil {
                guard let observed = readFrame(window), AX.isUsableFrame(observed) else { return failed(Self.unreadableMessage) }
                actual = observed
                anchored = WindowRecovery.anchoredOrigin(goal: goal, size: actual.size, display: bounds)
            }
        }
        let mustReach = crossDisplay || destinationKey != nil
        // Some apps apply the position a beat after the size: one more look before calling the window misplaced.
        if Self.strayed(actual, from: goal, display: bounds) || (mustReach && topology.key(containing: actual) != destination) {
            do { try await Task.sleep(for: .milliseconds(40)) } catch {
                return generations[key] == generation ? stopped() : .superseded
            }
            guard generations[key] == generation else { return .superseded }
            guard valid() else { return stopped() }
            guard let settled = readFrame(window), AX.isUsableFrame(settled) else { return failed(Self.unreadableMessage) }
            actual = settled
            anchored = WindowRecovery.anchoredOrigin(goal: goal, size: actual.size, display: bounds)
        }
        // After the last wait: from here to the result nothing suspends.
        guard isValid(on: displayKeys, refresh: true) else { return stopped() }
        guard !mustReach || topology.key(containing: actual) == destination else {
            return failed("The app didn’t move the window to the requested display")
        }
        if sizes.quits == quits { sizes.learn(window, asked: goal.size, landed: actual.size) }
        guard Self.isPlaced(actual, from: now, goal: goal, anchored: anchored, display: bounds) else { return failed(Self.refusedMessage) }
        rememberPlacement(actual, of: window, from: before.frame)
        if !Self.matches(actual, before.frame) {
            let marker = record(before, of: window, batch: batch, order: claim.order)
            receipt?.withLock { $0 = MoveReceipt(moved: true, undoMarker: marker) }
        }
        let landed = CoordinateSpace.fromAX(actual, primaryHeight: primaryHeight)
        WindowMutationScope.placed?.note(window, from: CoordinateSpace.fromAX(before.frame, primaryHeight: primaryHeight), to: landed)
        return Self.isConstrained(landed: actual.size, goal: goal.size) ? .constrained(landed) : .applied(landed)
    }

    /// True while a move or Undo is still writing the window's frame.
    func isMoving(_ key: UndoKey) -> Bool { generations[key] != nil }

    /// Takes the window over from whatever is moving it. `start` is where Undo puts it if another move takes over.
    func claim(_ key: UndoKey, from start: RestingFrame) -> (generation: Int, permit: FrameWritePermit) {
        nextGeneration += 1
        generations[key] = nextGeneration
        glideStart[key] = start
        let permit = FrameWritePermit()
        writePermits.updateValue(permit, forKey: key)?.revoke()
        return (nextGeneration, permit)
    }

    /// False when something newer has taken the window over.
    @discardableResult func release(_ key: UndoKey, generation: Int) -> Bool {
        guard generations[key] == generation else { return false }
        generations[key] = nil
        glideStart[key] = nil
        writePermits[key] = nil
        return true
    }

    /// A tag for moves that undo in one press (a Tile): pass it to `apply`, then `mergeMoves` when they are done.
    /// `tileOn` is the display's storage key when the batch is a Tile, for Undo to report.
    func newBatch(tileOn: String? = nil) -> Int {
        let batch = undo.newBatch()
        nextGeneration += 1
        batchOrders[batch] = nextGeneration
        undoReports.tiles[batch] = tileOn
        return batch
    }

    /// `mergeMoves`, also saying whether ⌃⌥Z took `batch` back before it finished (its caller should then report that,
    /// not a result), and whether it left an undo step to `attach` to. One call, so no Undo can slip in between.
    func finishBatch(_ batch: Int) -> (undoMarker: Int?, cancelled: Bool, recorded: Bool) {
        let cancelled = cancelledBatches.contains(batch)
        return (mergeMoves(batch), cancelled, undo.holds(batch: batch))
    }

    /// Joins the moves tagged `batch` into one undo step; moves made meanwhile by anything else stay their own steps.
    /// Returns `undoMarker()` when the next undo takes back exactly this batch, nil otherwise (`WindowUndoHistory.merge`).
    @discardableResult func mergeMoves(_ batch: Int) -> Int? {
        batchOrders[batch] = nil
        cancelledBatches.remove(batch)
        undoReports.tiles[batch] = nil
        undoReports.stopped[batch] = nil
        return undo.merge(batch: batch)
    }

    /// Makes `batch` part of the step of the earlier `first`. Returns the undo marker as `mergeMoves` does.
    func joinBatch(_ batch: Int, to first: Int) -> Int? {
        undo.retag(batch, as: first)
        return undo.merge(batch: first)
    }

    /// See `WindowUndoHistory.attach`.
    func attach(_ changes: UndoStepChanges, toBatch batch: Int) -> Bool { undo.attach(changes, toBatch: batch) }

    /// Changes with every recorded move, merge and undo, so a caller can tell whether the latest step is still its own.
    func undoMarker() -> Int { undo.marker }

    /// On-screen normal-layer windows of other apps, in AppKit coordinates.
    func neighbourFrames(excluding window: WindowRef, primaryHeight: CGFloat) -> [CGRect] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        // Without a window ID, recognise the target by owner + frame.
        let targetFrame = window.windowID == nil ? AX.frame(window.element) : nil

        return list.compactMap { info -> CGRect? in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary) else { return nil }
            if let id = window.windowID, (info[kCGWindowNumber as String] as? CGWindowID) == id { return nil }
            if let targetFrame, pid == window.pid, bounds == targetFrame { return nil }
            return CoordinateSpace.fromAX(bounds, primaryHeight: primaryHeight)
        }
    }

    /// Checks off both the main actor and `WindowService`'s actor whether `pid` has a minimised window.
    nonisolated func hasMinimisedWindow(pid: pid_t) async -> Bool {
        if let known = facts.hasMinimised { return known(pid) }
        return await Self.previewRead(on: PreviewReadLane.queue(for: pid)) {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, Self.timeout)
            let windows = AX.value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
            return windows.contains { window in
                AXUIElementSetMessagingTimeout(window, Self.timeout)
                return AX.bool(window, kAXMinimizedAttribute) == true
            }
        } ?? false
    }

    // MARK: - Private

    static func key(for window: WindowRef) -> UndoKey {
        window.windowID.map { .window($0) } ?? .element(Int(bitPattern: CFHash(window.element)))
    }

    static func frontmostPID() -> pid_t? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        if let app = AX.element(system, kAXFocusedApplicationAttribute) {
            var pid: pid_t = 0
            if AXUIElementGetPid(app, &pid) == .success, pid > 0 { return pid }
        }
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid > 0 { return pid }
        return nil
    }
}
