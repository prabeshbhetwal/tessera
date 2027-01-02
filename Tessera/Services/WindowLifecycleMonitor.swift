import AppKit
import ApplicationServices
import os

private struct SendableAXElement: @unchecked Sendable {
    let element: AXUIElement
}

/// Observes app-level window creation, including Cmd-N and windows created without activating their app.
@MainActor
final class WindowLifecycleMonitor {
    var captureCreationContext: (() -> WindowMutationContext.Ticket)?
    var onCreated: ((pid_t, CGWindowID?, WindowMutationContext.Ticket?) -> Void)?
    var onFocusChanged: ((pid_t) -> Void)?
    private var knownWindows: [pid_t: Set<CGWindowID>]
    private let windowSnapshot: @Sendable (Set<pid_t>?) async -> [pid_t: Set<CGWindowID>]?
    private let reconcileInterval: Duration
    private let minReconcileInterval: Duration
    private let reconcileSizeThreshold: Int
    private let startedAt: ContinuousClock.Instant
    private var lastReconcileAt: ContinuousClock.Instant?
    private var reconcileTask: Task<Void, Never>?
    private var reconcileTaskID: UUID?
    private var reconcileActive = false
    /// Window IDs discovered while an off-main live-window snapshot is in flight so reconciliation never wipes them.
    private var discoveredDuringReconcile: [pid_t: Set<CGWindowID>] = [:]
    var isReconciling: Bool { reconcileActive }

    init(existingWindows: [pid_t: Set<CGWindowID>] = [:],
         windowSnapshot: (@Sendable (Set<pid_t>?) async -> [pid_t: Set<CGWindowID>]?)? = nil,
         reconcileInterval: Duration = .seconds(300),
         minReconcileInterval: Duration = .seconds(30),
         reconcileSizeThreshold: Int = 256) {
        knownWindows = existingWindows
        self.windowSnapshot = windowSnapshot ?? { pids in await WindowLifecycleMonitor.fetchWindowIDs(for: pids) }
        self.reconcileInterval = reconcileInterval
        self.minReconcileInterval = minReconcileInterval
        self.reconcileSizeThreshold = reconcileSizeThreshold
        startedAt = .now
    }
    func windowIDs(_ pid: pid_t) -> Set<CGWindowID> { knownWindows[pid] ?? [] }

    func remember(_ windows: [WindowRef]) {
        for window in windows { if let id = window.windowID { _ = recordKnown(id, for: window.pid) } }
    }
    func forget(_ windows: [WindowRef]) {
        for window in windows { if let id = window.windowID { knownWindows[window.pid]?.remove(id) } }
    }
    func focused(_ pid: pid_t) { onFocusChanged?(pid) }

    func created(_ pid: pid_t, windowID: CGWindowID?, origin: WindowMutationContext.Ticket? = nil) {
        if let windowID, !recordKnown(windowID, for: pid) { return }
        onCreated?(pid, windowID, origin)
    }

    @discardableResult
    private func recordKnown(_ id: CGWindowID, for pid: pid_t) -> Bool {
        if reconcileActive {
            discoveredDuringReconcile[pid, default: []].insert(id)
        }
        return knownWindows[pid, default: []].insert(id).inserted
    }

    private struct ObserverEntry {
        let observer: AXObserver
        let element: AXUIElement
        let refconBox: AXWeakBox<WindowLifecycleMonitor>
        let launchDate: Date?
    }

    private static let notifications = [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification]
    private var observers: [pid_t: ObserverEntry] = [:]
    private let activeRegistrations = OSAllocatedUnfairLock<[pid_t: AXObserverRegistration]>(initialState: [:])
    /// Observers that got focus changes but not window-created: asked again for it.
    private var lacksCreated: Set<pid_t> = []
    var needsPresenceFallback: Bool { !lacksCreated.isEmpty || !refusedAt.isEmpty }

    func observes(_ pid: pid_t) -> Bool { observers[pid] != nil && !lacksCreated.contains(pid) }
    /// Apps whose registration failed (hung, or no AX support), with when: each attempt is a synchronous call into the
    /// app on the main thread, so a refusing app is retried only after `retryAfter`, not on every refresh.
    private var refusedAt: [pid_t: ContinuousClock.Instant] = [:]
    private var pendingContinuation: Task<Void, Never>?
    private var pendingContinuationID: UUID?
    fileprivate private(set) var lifecycleGeneration = 0
    private static let retryAfter: Duration = .seconds(30)
    /// Caps synchronous AX registrations per main-thread turn so many running apps don't freeze the UI at launch.
    private static let maxRegistrationsPerPass = 6
    private nonisolated static let cgListQueue = DispatchQueue(label: "com.prabeshbhetwal.Tessera.lifecycle-cg", qos: .utility)
    fileprivate nonisolated static let windowIDQueue = DispatchQueue(
        label: "com.prabeshbhetwal.Tessera.lifecycle-ax", qos: .userInitiated, attributes: .concurrent)
    private let log = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "window-lifecycle")

    deinit {
        let remaining = activeRegistrations.withLock { state -> [AXObserverRegistration] in
            let values = Array(state.values)
            state.removeAll()
            return values
        }
        AXObserverCleanup.invalidateFromDeinit(remaining)
    }

    /// Tears down every per-app AXObserver and cancels any deferred refresh or reconciliation pass.
    func stop() {
        lifecycleGeneration += 1
        pendingContinuation?.cancel()
        pendingContinuation = nil
        pendingContinuationID = nil
        reconcileTask?.cancel()
        reconcileTask = nil
        endReconcileTracking()
        lastReconcileAt = nil
        for (pid, entry) in observers { removeObserver(entry, for: pid) }
        observers = [:]
        lacksCreated = []
        refusedAt = [:]
        knownWindows = [:]
    }

    /// Releases an exited process's observer and window history immediately.
    func forget(pid: pid_t) {
        if let entry = observers.removeValue(forKey: pid) {
            removeObserver(entry, for: pid)
        }
        lacksCreated.remove(pid)
        refusedAt[pid] = nil
        knownWindows[pid] = nil
    }

    /// Asks one app again now: a just-launched app often refuses until its run loop is up.
    /// Window-server `.optionAll` queries run off `@MainActor` and only when the PID has no observer yet.
    func observe(_ pid: pid_t) async {
        guard pid != ProcessInfo.processInfo.processIdentifier,
              NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular else { return }
        refusedAt[pid] = nil
        let generation = lifecycleGeneration
        let fetch = windowSnapshot
        let current: [pid_t: Set<CGWindowID>]? = if observers[pid] == nil {
            await fetch([pid])
        } else { nil }
        guard !Task.isCancelled, lifecycleGeneration == generation,
              NSRunningApplication(processIdentifier: pid)?.isTerminated == false else { return }
        register(pid, current: current)
    }

    func refresh() {
        let apps = NSWorkspace.shared.runningApplications.filter {
            // An app on its way out reports -1, and two can at once.
            $0.activationPolicy == .regular && $0.processIdentifier > 0
                && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }
        let launchDates = Dictionary(apps.map { ($0.processIdentifier, $0.launchDate) }, uniquingKeysWith: { first, _ in first })
        let live = Set(launchDates.keys)
        pruneDeadPIDs(live: live, launchDates: launchDates)
        refusedAt = refusedAt.filter { live.contains($0.key) && ContinuousClock.now - $0.value < Self.retryAfter }

        let pending = apps.map(\.processIdentifier).filter {
            refusedAt[$0] == nil && (observers[$0] == nil || lacksCreated.contains($0))
        }
        guard !pending.isEmpty else {
            pendingContinuation?.cancel()
            pendingContinuation = nil
            pendingContinuationID = nil
            reconcileKnownWindowsIfNeeded()
            return
        }
        // Let an in-flight multi-pass registration finish with its single `.optionAll` snapshot.
        guard pendingContinuation == nil else {
            reconcileKnownWindowsIfNeeded()
            return
        }

        let needsSnapshot = pending.contains { observers[$0] == nil }
        let shouldReconcile = needsSnapshot && shouldReconcileKnownWindows()
        if !needsSnapshot {
            reconcileKnownWindowsIfNeeded()
        }
        let generation = lifecycleGeneration
        let reconcileState: (token: UUID, candidates: Set<pid_t>)? = shouldReconcile ? beginReconcileTracking() : nil
        let continuationToken = UUID()
        pendingContinuationID = continuationToken
        let fetch = windowSnapshot
        pendingContinuation = Task { @MainActor [weak self] in
            defer {
                if let self, let reconcileState, self.reconcileTaskID == reconcileState.token {
                    self.endReconcileTracking()
                }
                if let self, self.pendingContinuationID == continuationToken {
                    self.pendingContinuation = nil
                    self.pendingContinuationID = nil
                }
            }
            let snapshot: [pid_t: Set<CGWindowID>]? = if needsSnapshot {
                await fetch(nil)
            } else { nil }
            guard let self, !Task.isCancelled, self.lifecycleGeneration == generation else { return }
            if let reconcileState {
                self.applyReconcileSnapshot(snapshot, candidates: reconcileState.candidates, token: reconcileState.token)
            }
            await self.registerInPasses(pending, snapshot: snapshot, generation: generation)
        }
    }

    /// Runs a bounded, throttled off-main reconciliation of live window IDs so long-lived processes do not accumulate
    /// stale IDs in `knownWindows`, while preserving any IDs discovered while the off-main snapshot is in flight.
    func reconcileKnownWindowsIfNeeded(now: ContinuousClock.Instant = .now) {
        guard shouldReconcileKnownWindows(now: now) else { return }
        let generation = lifecycleGeneration
        let state = beginReconcileTracking(now: now)
        let fetch = windowSnapshot
        reconcileTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.reconcileTaskID == state.token {
                    self.reconcileTask = nil
                    self.endReconcileTracking()
                }
            }
            let snapshot = await fetch(nil)
            guard let self, !Task.isCancelled, self.lifecycleGeneration == generation else { return }
            self.applyReconcileSnapshot(snapshot, candidates: state.candidates, token: state.token)
        }
    }

    private var totalKnownWindowCount: Int {
        knownWindows.values.reduce(0) { $0 + $1.count }
    }

    private func shouldReconcileKnownWindows(now: ContinuousClock.Instant = .now) -> Bool {
        guard !knownWindows.isEmpty, !reconcileActive else { return false }
        guard let lastAttempt = lastReconcileAt else {
            return now - startedAt >= reconcileInterval || totalKnownWindowCount >= reconcileSizeThreshold
        }
        if now - lastAttempt >= reconcileInterval { return true }
        return totalKnownWindowCount >= reconcileSizeThreshold && now - lastAttempt >= minReconcileInterval
    }

    private func beginReconcileTracking(now: ContinuousClock.Instant = .now) -> (token: UUID, candidates: Set<pid_t>) {
        let token = UUID()
        lastReconcileAt = now
        reconcileActive = true
        reconcileTaskID = token
        discoveredDuringReconcile = [:]
        return (token: token, candidates: Set(knownWindows.keys))
    }

    private func endReconcileTracking() {
        reconcileActive = false
        reconcileTaskID = nil
        discoveredDuringReconcile = [:]
    }

    private func applyReconcileSnapshot(_ snapshot: [pid_t: Set<CGWindowID>]?, candidates: Set<pid_t>, token: UUID) {
        guard reconcileTaskID == token else { return }
        let protected = discoveredDuringReconcile
        endReconcileTracking()
        // Never wipe `knownWindows` on a failed/empty WindowServer snapshot (e.g. fast user switching).
        guard let snapshot, !snapshot.isEmpty else { return }
        for pid in candidates {
            guard let existing = knownWindows[pid] else { continue }
            let liveIDs = snapshot[pid] ?? []
            let newlyDiscovered = protected[pid] ?? []
            let retained = existing.filter { liveIDs.contains($0) || newlyDiscovered.contains($0) }
            if retained.isEmpty {
                knownWindows.removeValue(forKey: pid)
            } else {
                knownWindows[pid] = retained
            }
        }
    }

    private func pruneDeadPIDs(live: Set<pid_t>, launchDates: [pid_t: Date?]) {
        for pid in Array(observers.keys) {
            let stale = !live.contains(pid) || observers[pid]?.launchDate != launchDates[pid, default: nil]
            guard stale else { continue }
            if let entry = observers.removeValue(forKey: pid) {
                removeObserver(entry, for: pid)
            }
            lacksCreated.remove(pid)
            knownWindows[pid] = nil
        }
        // Prune dead PIDs from `knownWindows`, while keeping live accessory/tray apps whose windows may be tiled.
        for pid in Array(knownWindows.keys) where !live.contains(pid) {
            if NSRunningApplication(processIdentifier: pid)?.isTerminated != false {
                knownWindows[pid] = nil
            }
        }
    }

    private func registerInPasses(_ pids: [pid_t], snapshot: [pid_t: Set<CGWindowID>]?, generation: Int) async {
        var attempted = 0
        for pid in pids {
            guard !Task.isCancelled, lifecycleGeneration == generation else { return }
            guard refusedAt[pid] == nil,
                  observers[pid] == nil || lacksCreated.contains(pid),
                  NSRunningApplication(processIdentifier: pid)?.isTerminated == false else { continue }
            if attempted > 0, attempted.isMultiple(of: Self.maxRegistrationsPerPass) {
                await Task.yield()
                guard !Task.isCancelled, lifecycleGeneration == generation else { return }
            }
            attempted += 1
            register(pid, current: snapshot)
        }
    }

    private nonisolated static func fetchWindowIDs(for pids: Set<pid_t>?) async -> [pid_t: Set<CGWindowID>]? {
        await withCheckedContinuation { continuation in
            cgListQueue.async {
                guard let rows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]],
                      !rows.isEmpty else {
                    continuation.resume(returning: nil)
                    return
                }
                var current: [pid_t: Set<CGWindowID>] = [:]
                for row in rows {
                    guard let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                          let id = row[kCGWindowNumber as String] as? CGWindowID else { continue }
                    if let pids, !pids.contains(pid) { continue }
                    current[pid, default: []].insert(id)
                }
                continuation.resume(returning: current)
            }
        }
    }

    private func removeObserver(_ entry: ObserverEntry, for pid: pid_t) {
        let registration = activeRegistrations.withLock { $0.removeValue(forKey: pid) }
            ?? AXObserverRegistration(observer: entry.observer, elements: [entry.element],
                                      notifications: Self.notifications, refconBox: entry.refconBox)
        AXObserverCleanup.invalidate(registration)
    }

    /// Creates the app's observer, or asks an observer that only got focus changes for window-created again.
    private func register(_ pid: pid_t, current: [pid_t: Set<CGWindowID>]?) {
        if let entry = observers[pid] {
            guard lacksCreated.contains(pid) else { return }
            let context = Unmanaged.passUnretained(entry.refconBox).toOpaque()
            if AXObserverAddNotification(entry.observer, entry.element, kAXWindowCreatedNotification as CFString, context) == .success {
                lacksCreated.remove(pid)
            } else {
                refusedAt[pid] = .now
            }
            return
        }
        // AX can announce an existing window again after unhide or accessibility-tree recreation.
        if let current, let ids = current[pid] {
            for id in ids { _ = recordKnown(id, for: pid) }
        }
        var value: AXObserver?
        guard AXObserverCreate(pid, windowLifecycleCallback, &value) == .success, let observer = value else { return }
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.3)
        let box = AXWeakBox(self)
        let context = Unmanaged.passUnretained(box).toOpaque()
        let created = AXObserverAddNotification(observer, element, kAXWindowCreatedNotification as CFString, context)
        // A hung app that refused the first is not asked a second time on the main thread.
        let focus = created == .cannotComplete ? created
            : AXObserverAddNotification(observer, element, kAXFocusedWindowChangedNotification as CFString, context)
        guard created == .success || focus == .success else {
            refusedAt[pid] = .now
            log.notice("Window observation unavailable for pid \(pid): \(created.rawValue)")
            return
        }
        if created != .success { lacksCreated.insert(pid); refusedAt[pid] = .now }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        let launchDate = NSRunningApplication(processIdentifier: pid)?.launchDate
        observers[pid] = ObserverEntry(observer: observer, element: element, refconBox: box, launchDate: launchDate)
        let registration = AXObserverRegistration(observer: observer, elements: [element],
                                                  notifications: Self.notifications, refconBox: box)
        activeRegistrations.withLock { $0[pid] = registration }
    }
}

private func windowLifecycleCallback(_: AXObserver, _ element: AXUIElement, _ notification: CFString,
                                     _ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success else { return }
    let observedPID = pid
    let created = notification as String == kAXWindowCreatedNotification
    let box = Unmanaged<AXWeakBox<WindowLifecycleMonitor>>.fromOpaque(context).takeUnretainedValue()
    if !created {
        MainActor.assumeIsolated { box.owner?.focused(observedPID) }
        return
    }
    guard let receipt = MainActor.assumeIsolated({
        box.owner.map { (generation: $0.lifecycleGeneration, origin: $0.captureCreationContext?()) }
    }) else { return }
    // Read the window ID off `@MainActor` so a slow launching app never blocks the UI thread.
    let wrapped = SendableAXElement(element: element)
    WindowLifecycleMonitor.windowIDQueue.async {
        AXUIElementSetMessagingTimeout(wrapped.element, 0.3)
        let observedWindowID = SPI.windowID(of: wrapped.element)
        Task { @MainActor in
            guard let monitor = box.owner, monitor.lifecycleGeneration == receipt.generation else { return }
            monitor.created(observedPID, windowID: observedWindowID, origin: receipt.origin)
        }
    }
}
