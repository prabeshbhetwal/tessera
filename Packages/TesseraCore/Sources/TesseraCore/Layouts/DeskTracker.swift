import CoreGraphics
import Foundation

/// Decides when an arrangement counts as settled, from looks at the windows that other events caused.
///
/// - An arrangement is settled when no window has moved for `settleTime`. Windows opened more recently are left out.
/// - After a display change or a wake, and when Tessera starts with something remembered, the windows are where macOS put
///   them, not where the person did. Those keep their old entry until the person or a Tessera command moves them
///   (`vouch`), or they are found at their remembered place. An app moving its own window again doesn't count.
public struct DeskTracker: Equatable, Sendable {
    public static let settleTime: TimeInterval = 600
    /// From activity to the look that follows it, so a burst of events costs one look.
    public static let activityDelay: TimeInterval = 120
    /// macOS and apps go on moving windows for a while after a display change.
    public static let arrivalDelay: TimeInterval = 20

    /// The displays as connected at a look. `changes` counts display changes and wakes, so a display that left and came
    /// back between two looks is noticed too.
    public struct Setup: Equatable, Sendable {
        public var key: [String]
        public var frames: [CGRect]
        public var changes: Int

        /// `nil` when nothing can be remembered for these displays (see `DeskMemory.key(for:)`).
        public init?(_ displays: [DisplayContext], changes: Int) {
            guard let key = DeskMemory.key(for: displays) else { return nil }
            self.key = key
            frames = DisplayResolver.ordered(displays).map(\.frame)
            self.changes = changes
        }
    }

    private struct Sighting: Equatable, Sendable {
        var frame: CGRect
        var since: Date
        /// The person put it here, as far as Tessera can tell.
        var trusted: Bool
    }

    private var setup: Setup?
    private var windows: [OpenWindow.Identity: Sighting] = [:]
    /// Windows that existed at the last display change, on screen or not. One that appears later was moved by macOS too.
    private var present: Set<OpenWindow.Identity> = []
    private var lastMove = Date.distantPast
    /// The windows were put where they are by the person, before Tessera had anything to remember.
    private var trustsMoves = false
    private struct Vouch: Equatable, Sendable { var frame: CGRect; var changes: Int }
    /// Where the person or a command has put windows since the last look, with the count of display changes at the time.
    private var vouched: [OpenWindow.Identity: Vouch] = [:]

    public init() {}

    public struct Outcome: Equatable, Sendable {
        /// The arrangement to remember, or nil when it hasn't settled or nothing changed.
        public var desk: SavedDesk?
        /// When to look again without waiting for anything to happen; nil when there is nothing to wait for.
        public var next: TimeInterval?
    }

    /// The person or a Tessera command has just put these windows there. A window found somewhere else has moved again
    /// since, and nobody vouches for that.
    public mutating func vouch(for windows: [OpenWindow.Identity: CGRect], changes: Int) {
        for (window, frame) in windows { vouched[window] = Vouch(frame: frame, changes: changes) }
    }

    /// `open` are the windows on screen; `existing` also holds those minimised, hidden or on another desktop. `starts`
    /// holds when each running process started.
    public mutating func look(at open: [OpenWindow], existing: Set<OpenWindow.Identity>, displays: [DisplayContext],
                              changes: Int, starts: [Int32: Double] = [:], memory: DeskMemory, now: Date) -> Outcome {
        guard let setup = Setup(displays, changes: changes) else {
            self = DeskTracker()
            return Outcome()
        }
        let saved = memory.history(for: setup.key).first
        let arriving = self.setup != setup
        // The first look with nothing remembered at all is a new user's own arrangement.
        let trustsArrival = self.setup == nil && memory.desks.isEmpty
        if arriving {
            windows = [:]
            present = existing
            lastMove = now
            self.setup = setup
            trustsMoves = trustsArrival
        }
        // A minimised window, or one whose app didn't answer this time, is still the window it was.
        windows = windows.filter { existing.contains($0.key) }
        vouched = vouched.filter { $0.value.changes == changes }
        observe(open, displays: displays, saved: saved, arriving: arriving, trustsArrival: trustsArrival, now: now)
        // One that isn't here yet, such as a window on another desktop, is still vouched for when it appears.
        for window in open { window.identity.map { vouched[$0] = nil } }

        let settlesAt = lastMove.addingTimeInterval(Self.settleTime)
        let waiting = open.compactMap { $0.identity.flatMap { windows[$0] }?.since.addingTimeInterval(Self.settleTime) }
            .filter { $0 > now }
        guard settlesAt <= now else { return Outcome(next: settlesAt.timeIntervalSince(now)) }
        let next = waiting.min().map { $0.timeIntervalSince(now) }
        let entries = entries(open, existing: existing, displays: displays, starts: starts, saved: saved, now: now)
        guard !entries.isEmpty, entries != saved?.windows else { return Outcome(next: next) }
        var desk = SavedDesk(displays: setup.key, windows: entries, updated: now)
        // An app that quit keeps its place in the desk it was part of, not in a new one.
        if let saved, desk.differs(from: saved) {
            desk.windows.removeAll { $0.identity.map { !existing.contains($0) } ?? false }
        }
        return Outcome(desk: desk, next: next)
    }

    private mutating func observe(_ open: [OpenWindow], displays: [DisplayContext], saved: SavedDesk?, arriving: Bool,
                                  trustsArrival: Bool, now: Date) {
        for window in open {
            guard let identity = window.identity else { continue }
            let old = saved?.windows.filter { $0.place.bundleID == window.bundleID } ?? []
            let atHome = old.contains { entry in
                (entry.identity == nil || entry.identity == identity) && displays.contains {
                    $0.id.storageKey == entry.place.display && WindowPlace.matches(entry.place.frame(on: $0), window.frame)
                }
            }
            let placed = atHome || vouched[identity].map { WindowPlace.matches($0.frame, window.frame) } == true
            if let before = windows[identity] {
                let moved = !WindowPlace.matches(before.frame, window.frame)
                if moved { lastMove = now }
                windows[identity] = Sighting(frame: window.frame, since: moved ? now : before.since,
                                             trusted: placed || (before.trusted && (!moved || trustsMoves)))
                continue
            }
            // After a restart an app may open late, still where macOS put it. Its remembered place has no number then.
            let reopened = old.contains { $0.identity == nil }
            let opened = !arriving && !present.contains(identity) && !reopened
            windows[identity] = Sighting(frame: window.frame, since: now, trusted: placed || trustsArrival || opened)
        }
    }

    /// What to remember now, front-most first, then the entries kept from before.
    private func entries(_ open: [OpenWindow], existing: Set<OpenWindow.Identity>, displays: [DisplayContext],
                         starts: [Int32: Double], saved: SavedDesk?, now: Date) -> [SavedDesk.Window] {
        var placed: [SavedDesk.Window] = []
        for window in open {
            guard let identity = window.identity, let sighting = windows[identity], sighting.trusted,
                  now.timeIntervalSince(sighting.since) >= Self.settleTime,
                  let display = DisplayResolver.display(containing: window.frame, in: displays),
                  let place = WindowPlace(bundleID: window.bundleID, frame: window.frame, on: display) else { continue }
            placed.append(SavedDesk.Window(place: place, identity: identity, started: starts[identity.pid]))
        }
        let old = saved?.windows ?? []
        let replaced = Set(SavedDesk.pairs(placed, old).map(\.old))
        // Kept: a window that is only out of sight, one that hasn't opened again since this Mac started, and those of an
        // app that has quit. A window closed by an app that is still running is gone.
        let kept = old.indices.filter { !replaced.contains($0) }.map { old[$0] }.filter { entry in
            guard let identity = entry.identity else { return true }
            return existing.contains(identity) || !entry.isRunning(starts)
        }
        // Unchanged places keep their old numbers, so rounding never rewrites the file.
        let result = (placed + kept).prefix(DeskMemory.windowCapacity).map { entry in
            old.first {
                $0.identity == entry.identity && $0.place.bundleID == entry.place.bundleID
                    && $0.place.distance(to: entry.place) < 0.002
            } ?? entry
        }
        // Order alone (which window is in front) isn't a new arrangement.
        guard result.count == old.count, result.allSatisfy(old.contains) else { return result }
        return old
    }
}
