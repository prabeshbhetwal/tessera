import AppKit
import os
import TesseraCore

/// Keeps `DeskMemory` up to date for Restore My Desk, on this Mac only. It never moves a window.
///
/// It has no timer of its own: a look follows something Tessera already heard about (an app coming to the front, its own
/// move, a display change), and one more follows when an arrangement needs its settling time. A look asks the window
/// server first, and asks apps only when a window has moved, opened or closed since the last one.
@MainActor
final class DeskRecorder {
    /// What it asks about the Mac; the native checks replace it.
    struct Surroundings {
        /// Locked, a mouse button is down or Tessera is moving windows: nothing seen now has settled.
        var isBusy: @MainActor () -> Bool
        var now: @MainActor () -> Date = { Date() }
        var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    }

    private let model: SettingsModel
    private let displays: DisplayService
    private let windows: WindowService
    private let file: URL
    private let surroundings: Surroundings
    private var tracker = DeskTracker()
    private var remembers: Bool
    private var pending: (task: Task<Void, Never>, due: Date)?
    private var lastRead: WindowServerRead?
    private var lastChanges: UInt64?
    /// The last look left something to settle, so the next one must be complete.
    private var settling = false
    private var looking = false
    /// No look is waiting or under way. For the native checks.
    var isIdle: Bool { pending == nil && !looking }
    private let log = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "desk")
    private static let retryDelay: TimeInterval = 30

    init(model: SettingsModel, displays: DisplayService, windows: WindowService, file: URL,
         session: String = DeskRecorder.bootSession(), surroundings: Surroundings) {
        self.model = model
        self.displays = displays
        self.windows = windows
        self.file = file
        self.surroundings = surroundings
        remembers = model.settings.remembersDesk
        model.deskMemory = (try? Data(contentsOf: file)).flatMap { DeskMemory.decode($0, session: session) }
            ?? DeskMemory(session: session)
        model.forgetDesks = { [weak self] in self?.forget() }
        activity()
    }

    /// Something happened that may have moved a window.
    func activity() { schedule(after: DeskTracker.activityDelay) }

    func displaysChanged() {
        pending?.task.cancel()
        pending = nil
        settling = true
        schedule(after: DeskTracker.arrivalDelay)
    }

    func settingsChanged() {
        guard remembers != model.settings.remembersDesk else { return }
        remembers = model.settings.remembersDesk
        stop()
        tracker = DeskTracker()
        lastRead = nil
        activity()
    }

    func stop() {
        pending?.task.cancel()
        pending = nil
    }

    /// The person's choice in Settings. Recording starts again from the windows as they are now.
    private func forget() {
        stop()
        tracker = DeskTracker()
        lastRead = nil
        model.deskMemory.desks = []
        write()
        activity()
    }

    /// An earlier look already waiting covers this one.
    private func schedule(after delay: TimeInterval) {
        guard remembers else { return }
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
        guard remembers, Permissions.isAccessibilityTrusted else { return }
        guard !surroundings.isBusy() else { return schedule(after: Self.retryDelay) }
        let context = windows.mutationContext, ticket = context.capture()
        let connected = displays.displays
        guard connected.allSatisfy(ticket.topology.contains) else { return schedule(after: Self.retryDelay) }
        let server = await windows.readWindowServer()
        guard settling || server != lastRead || lastChanges != ticket.topologyVersion else { return }
        let desk = await windows.readDesk(on: connected, primaryHeight: ticket.topology.primaryHeight,
                                          excluding: Set(model.settings.excludedBundleIDs))
        // Changed while it was read: nothing seen now can be trusted, so look again later.
        guard remembers, connected == displays.displays, !surroundings.isBusy(),
              context.isCurrent(ticket, on: Set(connected.map(\.id.storageKey)), refreshSpaces: true) else {
            return schedule(after: Self.retryDelay)
        }
        (lastRead, lastChanges) = (server, ticket.topologyVersion)
        let existing = server.existing.union(desk.open.compactMap(\.identity))
        let outcome = tracker.look(at: desk.open, existing: existing, displays: connected,
                                   changes: Int(truncatingIfNeeded: ticket.topologyVersion), memory: model.deskMemory,
                                   now: surroundings.now())
        settling = outcome.next != nil
        if let desk = outcome.desk {
            model.deskMemory.record(desk)
            write()
        }
        if let next = outcome.next { schedule(after: next + 1) }
    }

    private func write() {
        let memory = model.deskMemory
        do {
            let folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(memory).write(to: file, options: .atomic)
            // It says which apps were open and where, so only this account may read it.
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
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
