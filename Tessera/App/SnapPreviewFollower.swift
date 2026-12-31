import CoreGraphics
import TesseraCore

/// What the outlines around a snap go by while the Ring is open.
struct SnapPreviewContext {
    let window: WindowRef
    let ticket: WindowMutationContext.Ticket
    /// False once the window about to move is somewhere else than when the Ring opened, or gone.
    var isInPlace = true
    /// A display that is changing, or hasn't been read yet, has no group.
    var surroundings: SnapSurroundings
    /// The tiled groups as they were read, to notice when one changes.
    var cohorts: [String: [WindowRef]] = [:]
}

/// Keeps `SnapPreviewContext` true while the Ring is open. It looks at the window server's list every `interval`, off the
/// main thread. A change clears that display alone, whatever is still being read, and only then are its apps asked again.
@MainActor
final class SnapPreviewFollower {
    /// How long an outline can outlast a change, besides the look itself.
    static let interval = Duration.milliseconds(200)
    /// How often a display with a window that didn't answer is read again, `retryPause` looks apart, before it waits for
    /// something to change.
    static let retries = 3
    private static let retryPause = 2

    private struct Look: Equatable {
        let windows: [WindowInSight]
        let cohort: [WindowRef]?
        let reserved: [CGRect]
    }

    private struct Watch {
        let seen: Look
        var reading: Task<Void, Never>?
        /// Looks to let pass before it is read, or nil when there is nothing more to ask.
        var wait: Int? = 0
        var retries = 0
    }

    private let executor: CommandExecutor
    private let current: CGRect
    private let displays: [DisplayContext]
    private let isNeeded: Bool
    private let update: (SnapPreviewContext) -> Void
    private var context: SnapPreviewContext
    private var watches: [String: Watch] = [:]
    private var height: CGFloat { context.ticket.topology.primaryHeight }

    init(_ executor: CommandExecutor, window: WindowRef, current: CGRect, displays: [DisplayContext],
         ticket: WindowMutationContext.Ticket, preview: PreviewSettings, update: @escaping (SnapPreviewContext) -> Void) {
        self.executor = executor
        self.current = current
        self.update = update
        self.displays = preview.showNeighbourGoals && executor.snapMovesNeighbours(of: window)
            ? displays.filter(ticket.topology.contains) : []
        isNeeded = preview.showCurrentOutline || !self.displays.isEmpty
        context = SnapPreviewContext(window: window, ticket: ticket, surroundings: SnapSurroundings(current: current))
    }

    /// Runs until its task is cancelled, or returns at once when neither outline can show.
    func run() async {
        defer { for watch in watches.values { watch.reading?.cancel() } }
        while isNeeded, !Task.isCancelled {
            if let list = await windowsInSight(), !Task.isCancelled { notice(list) }
            do { try await Task.sleep(for: Self.interval) } catch { return }
        }
    }

    private func windowsInSight() async -> [WindowInSight]? {
        await executor.windows.windowsInSight(including: context.window, primaryHeight: height)
    }

    private func look(at display: DisplayContext, in list: [WindowInSight]) -> Look {
        Look(windows: list.filter { display.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) },
             cohort: executor.splitWatcher.activeManagedCohort(on: display.id.storageKey, ticket: context.ticket)?.map(\.window),
             reserved: executor.snapReservations(on: display.id.storageKey, ticket: context.ticket))
    }

    private func notice(_ list: [WindowInSight]) {
        let window = context.window
        let isInPlace = list.contains {
            (window.windowID.map { [id = $0.id] in id == $0 } ?? ($0.pid == window.pid)) && WindowService.matches($0.frame, current)
        }
        var changed = isInPlace != context.isInPlace
        context.isInPlace = isInPlace
        for display in displays {
            let key = display.id.storageKey, now = look(at: display, in: list), last = watches[key]
            if last?.seen != now {
                last?.reading?.cancel()
                watches[key] = Watch(seen: now)
                if context.surroundings.groups.removeValue(forKey: key) != nil { changed = true }
                // It may be on its way somewhere: read it once a look finds it as it is now.
                if last != nil { continue }
            }
            guard watches[key]?.reading == nil, let wait = watches[key]?.wait else { continue }
            if wait > 0 { watches[key]?.wait = wait - 1 } else { read(display, seen: now) }
        }
        if changed { update(context) }
    }

    private func read(_ display: DisplayContext, seen: Look) {
        let key = display.id.storageKey
        watches[key]?.reading = Task {
            let read = await executor.readNeighbours(of: context.window, current: current, on: display, ticket: context.ticket)
            let list = await windowsInSight()
            // Cancelled by a change: the watch belongs to what came after it.
            guard !Task.isCancelled else { return }
            watches[key]?.reading = nil
            // Something changed under the read, so its frames may be from before.
            guard let list, look(at: display, in: list) == seen else { return }
            context.surroundings.groups[key] = read.group
            // An uncertain read knows no limits, and all displays share them: keep what another read found.
            if read.group.isCertain { context.surroundings.limits = read.limits }
            context.cohorts[key] = seen.cohort
            let retries = watches[key]?.retries ?? 0
            watches[key]?.wait = !read.group.isCertain && retries < Self.retries ? Self.retryPause : nil
            watches[key]?.retries = retries + 1
            update(context)
        }
    }
}
