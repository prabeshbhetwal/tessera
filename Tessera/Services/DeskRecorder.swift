import AppKit
import os
import TesseraCore

/// Keeps `DeskMemory` up to date for Restore My Desk, on this Mac only. It never moves a window.
///
/// It has no timer of its own: a look follows something Tessera heard about (an app coming to the front, its own move, a
/// window dragged, a display change), and one more follows when an arrangement needs its settling time. A look asks the
/// window server first, and asks apps only when a window has moved, opened or closed since the last one.
@MainActor
final class DeskRecorder {
    /// What it asks about the Mac; the native checks replace it.
    struct Surroundings {
        /// Locked, or another user's session is on screen: nothing changes until the person is back.
        var isAway: @MainActor () -> Bool = { SplitWatchers.Attendance.live.isAway() }
        /// A mouse button is down or Tessera is moving windows: nothing seen now has settled.
        var isBusy: @MainActor () -> Bool
        /// Hears drags and the person coming back for itself.
        var listens = true
        var now: @MainActor () -> Date = { Date() }
        var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    }

    private let model: SettingsModel
    private let displays: DisplayService
    private let windows: WindowService
    private let file: DeskFile
    private let surroundings: Surroundings
    private var tracker = DeskTracker()
    private var remembers: Bool
    private var stopped = false
    private var pending: (task: Task<Void, Never>, due: Date)?
    private var lastRead: WindowServerRead?
    private var lastChanges: Int?
    /// Display changes and wakes so far. macOS moves windows at both, and a wake changes nothing else Tessera can see.
    private var arrivals = 0
    private var changes: Int { arrivals + Int(truncatingIfNeeded: windows.mutationContext.snapshot().topologyVersion) }
    private(set) var loading: Task<Void, Never>?
    /// A look came up while the person was away; it runs once they are back.
    private var isWaiting = false
    private var drags: WindowDragWatch?
    /// The file is being deleted: a look already under way must not write it back.
    private var forgetting: Task<String?, Never>?
    private var forgetGeneration: UInt64 = 0
    private final class ObserverTeardownBox: @unchecked Sendable {
        let entries: [(NotificationCenter, NSObjectProtocol)]
        init(_ entries: [(NotificationCenter, NSObjectProtocol)]) { self.entries = entries }
        @MainActor func removeAll() { for (center, token) in entries { center.removeObserver(token) } }
    }
    private let notificationTokens = OSAllocatedUnfairLock<[(NotificationCenter, NSObjectProtocol)]>(uncheckedState: [])
    /// The file doesn't have what is remembered yet. The next look tries again, and so does quitting.
    private var isUnsaved = false
    /// Something is still to settle, or has just been put in place, so the next look must be complete.
    private var settling = false
    private var looking = false
    /// No look is waiting or under way. For the native checks.
    var isIdle: Bool { loading == nil && pending == nil && !looking }
    private let log = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "desk")
    private static let retryDelay: TimeInterval = 30

    init(model: SettingsModel, displays: DisplayService, windows: WindowService, file: URL,
         session: String = DeskRecorder.bootSession(), surroundings: Surroundings) {
        self.model = model
        self.displays = displays
        self.windows = windows
        self.file = DeskFile(file)
        self.surroundings = surroundings
        remembers = model.settings.remembersDesk
        model.deskMemory = DeskMemory(session: session)
        model.forgetDesks = { [weak self] in await self?.forget() }
        if surroundings.listens { listen() }
        loading = Task { [weak self, file = self.file] in
            let stored = await file.load()
            guard let self else { return }
            model.hasDeskFile = stored.exists
            if let memory = stored.data.flatMap({ DeskMemory.decode($0, session: session) }) {
                model.deskMemory = memory
                // A desk may name a display by the key it had beside its twin. Nothing looks until `loading` is nil.
                displays.registerFamilies(from: memory.desks.flatMap { $0.displays + $0.windows.map(\.place.display) })
            }
            loading = nil
            watchDrags()
            activity()
        }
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

    private func listen() {
        drags = WindowDragWatch(read: { [windows] in await windows.windowsInFront() },
                                onMoved: { [weak self] in self?.movedByHand([$0: $1]) })
        let back: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.returned() } }
        var added: [(NotificationCenter, NSObjectProtocol)] = []
        for (center, name) in [(DistributedNotificationCenter.default() as NotificationCenter, Notification.Name("com.apple.screenIsUnlocked")),
                               (NSWorkspace.shared.notificationCenter, NSWorkspace.sessionDidBecomeActiveNotification)] {
            added.append((center, center.addObserver(forName: name, object: nil, queue: .main, using: back)))
        }
        notificationTokens.withLockUnchecked { $0.append(contentsOf: added) }
    }

    /// Only while there is something to remember or to go back from.
    private func watchDrags() {
        drags?.isOn = !stopped && loading == nil && (remembers || !model.deskMemory.desks.isEmpty)
    }

    func resume() {
        guard stopped else { return }
        stopped = false
        watchDrags()
        activity()
    }

    /// Something happened that may have moved a window.
    func activity() { schedule(after: DeskTracker.activityDelay) }

    /// The person moved these windows there, in the window server's coordinates.
    func movedByHand(_ moved: [OpenWindow.Identity: CGRect]) {
        windows.moves.add()
        let height = windows.mutationContext.snapshot().topology.primaryHeight
        placed(moved.mapValues { CoordinateSpace.fromAX($0, primaryHeight: height) })
        activity()
    }

    /// A command put these windows there.
    func placed(_ moved: [OpenWindow.Identity: CGRect]) {
        tracker.vouch(for: moved, changes: changes)
        // Look even if the window server says nothing has moved since the last time.
        settling = true
    }

    /// The screen is unlocked, or this user's session is back.
    func returned() {
        guard isWaiting else { return }
        isWaiting = false
        activity()
    }

    /// A display came, went or changed, or the Mac woke.
    func displaysChanged() {
        arrivals += 1
        windows.moves.add()
        pending?.task.cancel()
        pending = nil
        settling = true
        schedule(after: DeskTracker.arrivalDelay)
    }

    func settingsChanged() {
        guard remembers != model.settings.remembersDesk else { return }
        remembers = model.settings.remembersDesk
        stopLooking()
        tracker = DeskTracker()
        lastRead = nil
        watchDrags()
        activity()
    }

    /// Tessera is quitting, or can't see windows any more.
    func stop() {
        stopped = true
        stopLooking()
        drags?.isOn = false
        guard isUnsaved, forgetting == nil, let data = try? JSONEncoder().encode(model.deskMemory) else { return }
        file.saveNow(data)
    }

    private func stopLooking() {
        isWaiting = false
        pending?.task.cancel()
        pending = nil
    }

    /// The person's choice in Settings. Recording starts again from the windows as they are now.
    /// Asking twice waits for the same answer.
    private func forget() async -> String? {
        if let forgetting { return await forgetting.value }
        let task = Task { await deleteFile() }
        forgetting = task
        let problem = await task.value
        forgetting = nil
        activity()
        return problem
    }

    private func deleteFile() async -> String? {
        await loading?.value
        stopLooking()
        forgetGeneration &+= 1
        do { try await file.remove() } catch {
            log.error("couldn’t delete the remembered desks: \(error.localizedDescription, privacy: .public)")
            return "Tessera couldn’t delete what it remembered: \(error.localizedDescription)"
        }
        tracker = DeskTracker()
        lastRead = nil
        model.deskMemory.desks = []
        windows.moves.add()
        isUnsaved = false
        model.hasDeskFile = false
        watchDrags()
        return nil
    }

    /// An earlier look already waiting covers this one.
    private func schedule(after delay: TimeInterval) {
        guard !stopped, remembers, loading == nil else { return }
        let due = surroundings.now().addingTimeInterval(delay)
        if let pending, pending.due <= due { return }
        pending?.task.cancel()
        let sleep = surroundings.sleep
        pending = (Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.pending = nil
            self?.looking = true
            await self?.look()
            self?.looking = false
        }, due)
    }

    private func look() async {
        guard !stopped, remembers, Permissions.isAccessibilityTrusted else { return }
        guard !surroundings.isAway() else { return isWaiting = true }
        guard !surroundings.isBusy() else { return schedule(after: Self.retryDelay) }
        if isUnsaved, forgetting == nil { await write() }
        let context = windows.mutationContext, ticket = context.capture(), changes = changes
        let connected = displays.displays
        guard connected.allSatisfy(ticket.topology.contains) else { return schedule(after: Self.retryDelay) }
        let server = await windows.readWindowServer()
        guard settling || server != lastRead || lastChanges != changes else { return }
        let desk = await windows.readDesk(on: connected, primaryHeight: ticket.topology.primaryHeight,
                                          excluding: Set(model.settings.excludedBundleIDs))
        // Changed while it was read: nothing seen now can be trusted, so look again later.
        guard !stopped, remembers, forgetting == nil, connected == displays.displays, changes == self.changes, !surroundings.isBusy(), !surroundings.isAway(),
              context.isCurrent(ticket, on: Set(connected.map(\.id.storageKey)), refreshSpaces: true) else {
            return schedule(after: Self.retryDelay)
        }
        (lastRead, lastChanges) = (server, changes)
        let existing = server.existing.union(desk.open.compactMap(\.identity))
        let pids = desk.open.compactMap { $0.identity?.pid }
            + model.deskMemory.history(for: DeskMemory.key(for: connected)).prefix(1).flatMap(\.windows).compactMap(\.pid)
        let outcome = tracker.look(at: desk.open, existing: existing, displays: connected,
                                   changes: changes, starts: windows.facts.starts(pids), memory: model.deskMemory,
                                   now: surroundings.now())
        settling = outcome.next != nil
        // An older desk brought back is already in the history, and stays where it is there.
        if let savedDesk = outcome.desk, model.restoredDesk(windows.moves, seeing: desk.open) == nil {
            model.deskMemory.record(savedDesk)
            await write()
        }
        if let next = outcome.next { schedule(after: next + 1) }
    }

    private func write() async {
        guard forgetting == nil else { return }
        let memory = model.deskMemory
        let generation = forgetGeneration
        isUnsaved = true
        do {
            try await file.save(JSONEncoder().encode(memory))
            guard forgetting == nil, forgetGeneration == generation else { return }
            if model.deskMemory == memory { isUnsaved = false }
            model.hasDeskFile = true
        } catch {
            log.error("couldn’t write the remembered desks: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Changes each time this Mac starts. Without it, window numbers are never trusted across launches.
    static func bootSession() -> String {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else { return UUID().uuidString }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else { return UUID().uuidString }
        return String(decoding: bytes.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}
