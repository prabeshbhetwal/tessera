import AppKit
import ApplicationServices
import os
import TesseraCore

/// Gathering the windows a Tile or split works on. Kept apart from `WindowService.swift` for its line limit.
extension WindowService {
    /// Dedicated non-cooperative queue for read-only AX scans so slow Mach IPC never holds `actor WindowService`
    /// or starves Swift's cooperative thread pool.
    private static let axScanQueue = DispatchQueue(
        label: "com.prabeshbhetwal.Tessera.ax-scan",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private static let maxConcurrentScans = 6
    // A single limit across invocations, including watched-group reads and abandoned scans.
    private static let axWorkers: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.prabeshbhetwal.Tessera.ax-workers"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = maxConcurrentScans
        return queue
    }()

    /// Cancellation releases the caller immediately. The worker still occupies its operation-queue slot
    /// until an outstanding AX request returns, and late results cannot resume the caller twice.
    final class ScanCompletion<Value: Sendable>: Sendable {
        private struct State: Sendable {
            var continuation: CheckedContinuation<Value, Never>?
            var cancelled = false
        }
        private let state = OSAllocatedUnfairLock(initialState: State())
        private let empty: Value

        init(empty: Value) { self.empty = empty }

        var isCancelled: Bool { state.withLock { $0.cancelled } }

        func arm(_ continuation: CheckedContinuation<Value, Never>) -> Bool {
            let armed = state.withLock { state in
                guard !state.cancelled else { return false }
                state.continuation = continuation
                return true
            }
            if !armed { continuation.resume(returning: empty) }
            return armed
        }

        func resume(returning value: Value) {
            let continuation = state.withLock { state in
                defer { state.continuation = nil }
                return state.continuation
            }
            continuation?.resume(returning: value)
        }

        func cancel() {
            let continuation = state.withLock { state in
                state.cancelled = true
                defer { state.continuation = nil }
                return state.continuation
            }
            continuation?.resume(returning: empty)
        }
    }

    private struct PIDScanTarget: Sendable {
        let pid: pid_t
        let bundleID: String?
        let ids: Set<CGWindowID>
        let isHere: Bool
        let framesHere: [CGWindowID: CGRect]
    }

    private struct ScanSharedState: Sendable {
        var nextIndex = 0
        var patientAvailable: Bool
        var windows: [ScannedWindow] = []
        var skipped = 0
        var unread: [CGRect] = []
    }

    private struct VisibleScanResult: Sendable {
        let found: [(window: WindowRef, frame: CGRect)]
        let skipped: Int
        let unread: [CGRect]
        let onScreenIDs: [CGWindowID]
    }

    private struct WatchedScanResult: Sendable {
        let group: [(window: WindowRef, frame: CGRect)]?
        let onScreenIDs: [CGWindowID]
        /// An app didn't answer, so a nil `group` doesn't mean the windows have parted.
        var inconclusive = false
    }

    /// Standard windows of regular apps whose centre is on `display` (AppKit frame), with their AppKit frames, for
    /// tiling and splits. Skips Tessera, apps in `excluding`, minimised, hidden and full-screen windows, panels and
    /// dialogs, fixed-size windows (their size isn't settable), anything smaller than a tiny utility window, and windows
    /// wholly covered by others (fixed-size windows still count as covers): a buried duplicate
    /// is not one the user sees. Kept anyway: windows in `retaining` (a split's own members), and new windows of
    /// `joiningPID` (not in `existingWindowIDs`) that its expanded survivor may cover. `keepingCoveredByNewcomer`
    /// judges the other windows as if the joining app's new windows were not there (a display with no group, where a
    /// newcomer opens over the only other window); what was already buried stays out. `patient` asks one silent app
    /// again with a longer timeout. Front-most first.
    func visibleWindows(on display: CGRect, primaryHeight: CGFloat, excluding: Set<String>, retaining: [WindowRef] = [],
                        includingNewWindowsOf joiningPID: pid_t? = nil, existingWindowIDs: Set<CGWindowID> = [])
        async -> [(window: WindowRef, frame: CGRect)] {
        await visibleWindowsCounted(on: display, primaryHeight: primaryHeight, excluding: excluding, retaining: retaining,
                                    includingNewWindowsOf: joiningPID, existingWindowIDs: existingWindowIDs).found
    }

    /// `visibleWindows`, plus how much of this display couldn't be read: `skipped` counts each app that didn't answer
    /// and each window that didn't in an app that did, and `unread` has their frames.
    /// Explicit Tile commands may include fully covered windows on this display with `includeCovered`.
    /// Passing `requireZoomable: true` checks each candidate's zoom button off-MainActor during the background scan.
    func visibleWindowsCounted(on display: CGRect, primaryHeight: CGFloat, excluding: Set<String>,
                               retaining: [WindowRef] = [], includingNewWindowsOf joiningPID: pid_t? = nil,
                               existingWindowIDs: Set<CGWindowID> = [], admittedNewcomerIDs: Set<CGWindowID>? = nil,
                               keepingCoveredByNewcomer: Bool = false,
                               patient: Bool = false, includeCovered: Bool = false,
                               ignoringOcclusionOf ignoredWindow: WindowRef? = nil,
                               requireZoomable: Bool = false, soloCandidate: WindowRef? = nil, forPreview: Bool = false)
        async -> (found: [(window: WindowRef, frame: CGRect)], skipped: Int, unread: [CGRect]) {
        if let read = (includeCovered ? coveredWindowsOverride : nil) ?? visibleOverride {
            // Off the actor, as a real scan is, so a check that holds it holds up nothing else.
            let found = await Task.detached { read(display, primaryHeight, excluding, retaining) }.value
            let unread = unreadOverride?() ?? []
            return (found, unread.count, unread)
        }
        let scan = await withOrderedOutScan {
            let result = await Self.scanVisibleWindows(
                on: display, primaryHeight: primaryHeight, excluding: excluding, retaining: retaining,
                joiningPID: joiningPID, existingWindowIDs: existingWindowIDs, admittedNewcomerIDs: admittedNewcomerIDs,
                keepingCoveredByNewcomer: keepingCoveredByNewcomer, patient: patient,
                includeCovered: includeCovered, ignoredWindow: ignoredWindow, requireZoomable: requireZoomable,
                soloCandidate: soloCandidate, forPreview: forPreview)
            return (result, result.onScreenIDs)
        }
        guard !Task.isCancelled else { return ([], 0, []) }
        return (scan.found, scan.skipped, scan.unread)
    }

    /// Lightweight read for `SplitWatcher.currentGroup()`: inspects only the watched windows via batched AX snapshots
    /// and verifies occlusion against CGWindowList bounds without querying unrelated background apps via AX.
    /// `inconclusive` when an app that didn't answer is why there is no group.
    func watchedGroup(_ watched: [WindowRef], on display: CGRect, primaryHeight: CGFloat,
                      excluding: Set<String>) async -> (group: [(window: WindowRef, frame: CGRect)]?, inconclusive: Bool) {
        guard !watched.isEmpty,
              !watched.contains(where: { excluding.contains($0.bundleID ?? "") }) else { return (nil, false) }
        let scan = await withOrderedOutScan {
            let result = await Self.scanWatchedGroup(watched, on: display, primaryHeight: primaryHeight, excluding: excluding)
            return (result, result.onScreenIDs)
        }
        guard !Task.isCancelled else { return (group: nil, inconclusive: true) }
        return (group: scan.group, inconclusive: scan.inconclusive)
    }

    /// Runs an off-actor on-screen window scan and clears only `orderedOut` marks recorded at or before the scan began,
    /// so a stale off-actor CG snapshot can never erase newer `orderedOut` close evidence.
    func withOrderedOutScan<T: Sendable>(
        _ scan: @Sendable () async -> (value: T, onScreenIDs: [CGWindowID])
    ) async -> T {
        let scanStartGeneration = orderedOutGeneration
        let result = await scan()
        if !Task.isCancelled {
            clearOrderedOut(result.onScreenIDs, scanStartGeneration: scanStartGeneration)
        }
        return result.value
    }

    func clearOrderedOut(_ onScreenIDs: [CGWindowID], scanStartGeneration: UInt64) {
        guard !orderedOut.isEmpty else { return }
        for id in onScreenIDs {
            if let markedAt = orderedOut[id], markedAt <= scanStartGeneration {
                orderedOut.removeValue(forKey: id)
            }
        }
    }

    // MARK: - Off-Actor Scans

    private static func scanVisibleWindows(
        on display: CGRect, primaryHeight: CGFloat, excluding: Set<String>, retaining: [WindowRef],
        joiningPID: pid_t?, existingWindowIDs: Set<CGWindowID>, admittedNewcomerIDs: Set<CGWindowID>?,
        keepingCoveredByNewcomer: Bool,
        patient: Bool, includeCovered: Bool, ignoredWindow: WindowRef?, requireZoomable: Bool,
        soloCandidate: WindowRef?, forPreview: Bool
    ) async -> VisibleScanResult {
        let cancellation = ScanCompletion(empty: VisibleScanResult(found: [], skipped: 0, unread: [], onScreenIDs: []))
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard cancellation.arm(continuation) else { return }
                axScanQueue.async {
                    guard !cancellation.isCancelled else {
                        cancellation.resume(returning: VisibleScanResult(found: [], skipped: 0, unread: [], onScreenIDs: []))
                        return
                    }
                    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
                    guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
                        cancellation.resume(returning: VisibleScanResult(found: [], skipped: 0, unread: [], onScreenIDs: []))
                        return
                    }
                    let ownPID = ProcessInfo.processInfo.processIdentifier
                    var windowsByPID: [pid_t: Set<CGWindowID>] = [:]
                    var pidsHere: Set<pid_t> = []
                    var unknownDisplayPIDs: Set<pid_t> = []
                    var framesHere: [pid_t: [CGWindowID: CGRect]] = [:]
                    var depth: [CGWindowID: Int] = [:]
                    var onScreenIDs: [CGWindowID] = []
                    onScreenIDs.reserveCapacity(list.count)
                    let retainedIDs = Set(retaining.compactMap(\.windowID))

                    for (z, info) in list.enumerated() {
                        guard (info[kCGWindowLayer as String] as? Int) == 0,
                              let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                              let id = info[kCGWindowNumber as String] as? CGWindowID else { continue }
                        onScreenIDs.append(id)
                        // Presence and eligibility differ. Never lose an on-screen ID or
                        // a member we're tracking, even halfway through an app animation.
                        let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
                        guard retainedIDs.contains(id) || WindowInspection.mayBeVisible(info, bounds: bounds) else { continue }
                        windowsByPID[pid, default: []].insert(id)
                        if let bounds {
                            let frame = CoordinateSpace.fromAX(bounds, primaryHeight: primaryHeight)
                            if display.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                                pidsHere.insert(pid)
                                framesHere[pid, default: [:]][id] = frame
                            }
                        } else {
                            unknownDisplayPIDs.insert(pid)
                        }
                        depth[id] = z
                    }

                    // Restrict AX scans to apps with windows on this display plus any retained/joining/ignored PIDs.
                    var targetPIDs = pidsHere.union(unknownDisplayPIDs)
                    for ref in retaining { targetPIDs.insert(ref.pid) }
                    if let joiningPID { targetPIDs.insert(joiningPID) }
                    if let ignoredWindow { targetPIDs.insert(ignoredWindow.pid) }

                    var targets: [PIDScanTarget] = []
                    targets.reserveCapacity(targetPIDs.count)
                    for pid in targetPIDs {
                        guard let ids = windowsByPID[pid],
                              let app = NSRunningApplication(processIdentifier: pid),
                              app.activationPolicy == .regular, !app.isHidden,
                              !excluding.contains(app.bundleIdentifier ?? "") else { continue }
                        targets.append(PIDScanTarget(
                            pid: pid, bundleID: app.bundleIdentifier, ids: ids,
                            isHere: pidsHere.contains(pid), framesHere: framesHere[pid] ?? [:]
                        ))
                    }

                    if targets.isEmpty {
                        cancellation.resume(returning: VisibleScanResult(found: [], skipped: 0, unread: [], onScreenIDs: onScreenIDs))
                        return
                    }

                    let shared = OSAllocatedUnfairLock(initialState: ScanSharedState(patientAvailable: patient))
                    let depthMap = depth
                    let onScreen = onScreenIDs
                    let verifiedCandidate = targets.count == 1 ? soloCandidate : nil
                    let finish: @Sendable () -> Void = {
                        guard !cancellation.isCancelled else {
                            cancellation.resume(returning: VisibleScanResult(found: [], skipped: 0, unread: [], onScreenIDs: []))
                            return
                        }
                        let collected = shared.withLock { ($0.windows, $0.skipped, $0.unread) }
                        let found = Self.selectVisible(
                            collected.0, depth: depthMap, retaining: retaining, joiningPID: joiningPID,
                            existingWindowIDs: existingWindowIDs, admittedNewcomerIDs: admittedNewcomerIDs,
                            keepingCoveredByNewcomer: keepingCoveredByNewcomer, includeCovered: includeCovered, ignoredWindow: ignoredWindow, requireZoomable: requireZoomable)
                        cancellation.resume(returning: VisibleScanResult(
                            found: found, skipped: collected.1, unread: collected.2, onScreenIDs: onScreen))
                    }

                    let scanTargets = targets
                    let group = DispatchGroup()
                    let scan: @Sendable (PIDScanTarget?) -> Void = { only in
                        defer { group.leave() }
                        Self.runScanWorker(targets: scanTargets, only: only, shared: shared, display: display,
                                           primaryHeight: primaryHeight, requireZoomable: requireZoomable,
                                           soloCandidate: verifiedCandidate, cancellation: cancellation)
                    }
                    if forPreview {
                        for target in scanTargets {
                            group.enter()
                            PreviewReadLane.queue(for: target.pid).async { scan(target) }
                        }
                    } else {
                        for _ in 0..<min(scanTargets.count, maxConcurrentScans) {
                            group.enter()
                            axWorkers.addOperation { scan(nil) }
                        }
                    }
                    group.notify(queue: axScanQueue, execute: finish)
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    /// Reads the apps of `targets` with the other workers until none is left, or `only` one of them.
    private static func runScanWorker(
        targets: [PIDScanTarget], only: PIDScanTarget?, shared: OSAllocatedUnfairLock<ScanSharedState>,
        display: CGRect, primaryHeight: CGFloat, requireZoomable: Bool, soloCandidate: WindowRef?,
        cancellation: ScanCompletion<VisibleScanResult>
    ) {
        var localWindows: [ScannedWindow] = []
        var localSkipped = 0
        var localUnread: [CGRect] = []

        var given = only
        while !cancellation.isCancelled {
            let next = only != nil ? given : shared.withLock { state -> PIDScanTarget? in
                guard state.nextIndex < targets.count else { return nil }
                defer { state.nextIndex += 1 }
                return targets[state.nextIndex]
            }
            given = nil
            guard let target = next else { break }
            // Core Graphics can narrow the positive case to one known ID. AX still verifies eligibility.
            // Ambiguous results use the regular scan, including when the CG count is greater than one.
            if let soloCandidate, let id = soloCandidate.windowID, target.pid == soloCandidate.pid, target.ids == [id],
               case let .eligible(entry) = inspectWindow(
                   soloCandidate.element, pid: target.pid, bundleID: target.bundleID, knownID: id, display: display,
                   primaryHeight: primaryHeight, requireZoomable: requireZoomable),
               entry.resizable, entry.canZoom {
                localWindows.append(entry)
                continue
            }
            let axApp = AXUIElementCreateApplication(target.pid)
            AXUIElementSetMessagingTimeout(axApp, Self.timeout)
            var answer = AX.value(axApp, kAXWindowsAttribute) as? [AXUIElement]
            // A busy Chromium or Electron app often misses the short timeout. At most one slower ask per scan,
            // on the dedicated AX queue (never holding the actor or main thread).
            if answer == nil, target.isHere, !cancellation.isCancelled {
                let retryPatiently = shared.withLock { state -> Bool in
                    guard state.patientAvailable else { return false }
                    state.patientAvailable = false
                    return true
                }
                if retryPatiently {
                    AXUIElementSetMessagingTimeout(axApp, 1)
                    answer = AX.value(axApp, kAXWindowsAttribute) as? [AXUIElement]
                }
            }
            guard let windows = answer else {
                if target.isHere { localSkipped += 1; localUnread += target.framesHere.values }
                Self.log.notice("skipped \(target.bundleID ?? "?", privacy: .public): its windows couldn't be read")
                continue
            }
            var inspected: [WindowInspection] = []
            for element in windows {
                guard !cancellation.isCancelled else { break }
                inspected.append(inspectWindow(element, pid: target.pid, bundleID: target.bundleID, allowedIDs: target.ids,
                                               display: display, primaryHeight: primaryHeight,
                                               requireZoomable: requireZoomable))
            }
            localWindows += inspected.compactMap(\.scanned)
            let unreadable = WindowInspection.unreadFrames(inspected, here: target.framesHere)
            if !unreadable.isEmpty {
                localSkipped += unreadable.count
                localUnread += unreadable
                Self.log.notice("skipped \(unreadable.count) of \(target.bundleID ?? "?", privacy: .public)’s windows: they couldn't be read")
            }
        }

        let foundWindows = localWindows
        let skippedCount = localSkipped
        let unreadFrames = localUnread
        shared.withLock { state in
            state.windows += foundWindows
            state.skipped += skippedCount
            state.unread += unreadFrames
        }
    }

    private static func selectVisible(
        _ scanned: [ScannedWindow], depth: [CGWindowID: Int], retaining: [WindowRef], joiningPID: pid_t?,
        existingWindowIDs: Set<CGWindowID>, admittedNewcomerIDs: Set<CGWindowID>? = nil,
        keepingCoveredByNewcomer: Bool, includeCovered: Bool,
        ignoredWindow: WindowRef?, requireZoomable: Bool
    ) -> [(window: WindowRef, frame: CGRect)] {
        let ordered = scanned.sorted { depth[$0.window.windowID ?? 0, default: .max] < depth[$1.window.windowID ?? 0, default: .max] }
        let newcomer = ordered.map { entry in
            guard entry.window.pid == joiningPID, let id = entry.window.windowID else { return false }
            return !existingWindowIDs.contains(id) && (admittedNewcomerIDs?.contains(id) ?? true)
        }
        let forced = ordered.indices.map { newcomer[$0] || retaining.contains(ordered[$0].window) }
        let ignored = ordered.map { entry in
            ignoredWindow.map { $0 == entry.window } ?? false
        }
        let others = ordered.indices.filter {
            !(keepingCoveredByNewcomer && newcomer[$0] && ordered[$0].resizable) && !ignored[$0]
        }
        let selected = WindowVisibility.selectedIndices(
            others.map { ordered[$0].frame }, resizable: others.map { ordered[$0].resizable },
            forced: others.map { forced[$0] }, includeCovered: includeCovered)
        let kept = Set(selected.map { others[$0] })
        return ordered.indices.compactMap { index in
            let entry = ordered[index]
            let keep = kept.contains(index)
                || (keepingCoveredByNewcomer && newcomer[index] && entry.resizable)
                || (ignored[index] && entry.resizable)
            guard keep, !requireZoomable || entry.canZoom else { return nil }
            return (window: entry.window, frame: entry.frame)
        }
    }

    private static func scanWatchedGroup(
        _ watched: [WindowRef], on display: CGRect, primaryHeight: CGFloat, excluding: Set<String>
    ) async -> WatchedScanResult {
        let cancellation = ScanCompletion(empty: WatchedScanResult(group: nil, onScreenIDs: []))
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard cancellation.arm(continuation) else { return }
                axWorkers.addOperation {
                    guard !cancellation.isCancelled else {
                        cancellation.resume(returning: WatchedScanResult(group: nil, onScreenIDs: []))
                        return
                    }
                    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
                    guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
                        cancellation.resume(returning: WatchedScanResult(group: nil, onScreenIDs: [], inconclusive: true))
                        return
                    }
                    let ownPID = ProcessInfo.processInfo.processIdentifier
                    var depth: [CGWindowID: Int] = [:]
                    var onScreenIDs: [CGWindowID] = []
                    var cgOutsiders: [(id: CGWindowID, pid: pid_t, frame: CGRect, z: Int)] = []
                    let watchedIDs = Set(watched.compactMap(\.windowID))
                    guard watchedIDs.count == watched.count else {
                        cancellation.resume(returning: WatchedScanResult(group: nil, onScreenIDs: []))
                        return
                    }

                    for (z, info) in list.enumerated() {
                        guard (info[kCGWindowLayer as String] as? Int) == 0,
                              let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                              let id = info[kCGWindowNumber as String] as? CGWindowID else { continue }
                        onScreenIDs.append(id)
                        depth[id] = z
                        guard !watchedIDs.contains(id) else { continue }
                        guard let dict = info[kCGWindowBounds as String] as? NSDictionary,
                              let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary),
                              WindowInspection.mayBeVisible(info, bounds: bounds) else { continue }
                        let frame = CoordinateSpace.fromAX(bounds, primaryHeight: primaryHeight)
                        if display.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                            cgOutsiders.append((id: id, pid: pid, frame: frame, z: z))
                        }
                    }

                    guard watchedIDs.allSatisfy({ depth[$0] != nil }) else {
                        cancellation.resume(returning: WatchedScanResult(group: nil, onScreenIDs: onScreenIDs))
                        return
                    }

                    var appEligibility: [pid_t: (eligible: Bool, bundleID: String?)] = [:]
                    func appState(_ pid: pid_t) -> (eligible: Bool, bundleID: String?) {
                        if let cached = appEligibility[pid] { return cached }
                        let state: (Bool, String?) = if let app = NSRunningApplication(processIdentifier: pid),
                                                        app.activationPolicy == .regular, !app.isHidden,
                                                        !excluding.contains(app.bundleIdentifier ?? "") {
                            (true, app.bundleIdentifier)
                        } else { (false, nil) }
                        appEligibility[pid] = state
                        return state
                    }

                    var watchedScanned: [ScannedWindow] = []
                    watchedScanned.reserveCapacity(watched.count)
                    for ref in watched {
                        guard !cancellation.isCancelled else {
                            cancellation.resume(returning: WatchedScanResult(group: nil, onScreenIDs: []))
                            return
                        }
                        let info = appState(ref.pid)
                        let inspected = info.eligible ? ref.windowID.map { id in
                            inspectWindow(ref.element, pid: ref.pid, bundleID: info.bundleID, knownID: id, display: display,
                                          primaryHeight: primaryHeight, requireZoomable: false)
                        } : nil
                        guard case let .eligible(scanned)? = inspected, scanned.resizable else {
                            let silent = if case .unreadable? = inspected { true } else { false }
                            cancellation.resume(returning: WatchedScanResult(group: nil, onScreenIDs: onScreenIDs, inconclusive: silent))
                            return
                        }
                        watchedScanned.append(ScannedWindow(window: ref, frame: scanned.frame, resizable: true, canZoom: true))
                    }

                    watchedScanned.sort { depth[$0.window.windowID ?? 0, default: .max] < depth[$1.window.windowID ?? 0, default: .max] }
                    let watchedStack = watchedScanned.map { entry in
                        (frame: entry.frame, z: depth[entry.window.windowID ?? 0, default: .max])
                    }

                    // Fully buried windows cannot change exposure. Partially exposed background windows can still
                    // occlude other outsiders, so include them in the exact AX visibility check.
                    var suspectIDsByPID: [pid_t: Set<CGWindowID>] = [:]
                    for outsider in cgOutsiders {
                        guard appState(outsider.pid).eligible,
                              !Self.watchedTilesFullyCover(outsider.frame, at: outsider.z, watched: watchedStack) else { continue }
                        suspectIDsByPID[outsider.pid, default: []].insert(outsider.id)
                    }

                    if suspectIDsByPID.isEmpty {
                        let exposed = WindowVisibility.exposedIndices(watchedScanned.map(\.frame))
                        let group = exposed.count == watchedScanned.count ? watchedScanned.map { ($0.window, $0.frame) } : nil
                        cancellation.resume(returning: WatchedScanResult(group: group, onScreenIDs: onScreenIDs))
                        return
                    }

                    var combined = watchedScanned
                    for (pid, ids) in suspectIDsByPID where !cancellation.isCancelled {
                        let info = appState(pid)
                        let axApp = AXUIElementCreateApplication(pid)
                        AXUIElementSetMessagingTimeout(axApp, Self.timeout)
                        guard let elements = AX.value(axApp, kAXWindowsAttribute) as? [AXUIElement] else {
                            // A still-running covering app that timed out may occlude the watched group; treat as inconclusive.
                            if NSRunningApplication(processIdentifier: pid)?.isTerminated == false {
                                cancellation.resume(returning: WatchedScanResult(group: nil, onScreenIDs: onScreenIDs, inconclusive: true))
                                return
                            }
                            continue
                        }
                        for element in elements where !cancellation.isCancelled {
                            switch inspectWindow(element, pid: pid, bundleID: info.bundleID, allowedIDs: ids,
                                                 display: display, primaryHeight: primaryHeight,
                                                 requireZoomable: false) {
                            case let .eligible(scanned):
                                combined.append(scanned)
                            case let .unreadable(_, cover?):
                                combined.append(cover)
                            case .unreadable(_, cover: nil):
                                cancellation.resume(returning: WatchedScanResult(group: nil, onScreenIDs: onScreenIDs, inconclusive: true))
                                return
                            case .ineligible:
                                break
                            }
                        }
                    }
                    guard !cancellation.isCancelled else {
                        cancellation.resume(returning: WatchedScanResult(group: nil, onScreenIDs: []))
                        return
                    }
                    let visible = Self.selectVisible(
                        combined, depth: depth, retaining: [], joiningPID: nil, existingWindowIDs: [],
                        keepingCoveredByNewcomer: false, includeCovered: false, ignoredWindow: nil, requireZoomable: false)
                    let memberIndices = visible.indices.filter { watched.contains(visible[$0].window) }
                    guard memberIndices.count == watched.count else {
                        cancellation.resume(returning: WatchedScanResult(group: nil, onScreenIDs: onScreenIDs))
                        return
                    }
                    for index in visible.indices where !watched.contains(visible[index].window) {
                        let overlaps = memberIndices.filter { Self.rectsOverlap(visible[$0].frame, visible[index].frame) }
                        guard !overlaps.isEmpty, overlaps.allSatisfy({ $0 < index }) else {
                            cancellation.resume(returning: WatchedScanResult(group: nil, onScreenIDs: onScreenIDs))
                            return
                        }
                    }
                    let group = memberIndices.map { visible[$0] }
                    cancellation.resume(returning: WatchedScanResult(group: group, onScreenIDs: onScreenIDs))
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    static func watchedTilesFullyCover(_ frame: CGRect, at depth: Int, watched: [(frame: CGRect, z: Int)]) -> Bool {
        let ahead = watched.filter { $0.z < depth }.map(\.frame)
        return !ahead.isEmpty && !WindowVisibility.exposedIndices(ahead + [frame]).contains(ahead.count)
    }

    private static func rectsOverlap(_ a: CGRect, _ b: CGRect) -> Bool {
        let intersection = a.intersection(b)
        return intersection.width > 1 && intersection.height > 1
    }
}
