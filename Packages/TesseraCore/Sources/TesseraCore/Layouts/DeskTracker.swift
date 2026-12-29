import CoreGraphics
import Foundation

/// Decides when an arrangement counts as settled, from looks at the windows that other events caused.
///
/// - An arrangement is settled when no window has moved for `settleTime`. Windows opened more recently are left out.
/// - After a display change, and when Tessera starts with something remembered, the windows are where macOS put them,
///   not where the person did. Those keep their old entry until they move, or are found at their remembered place.
public struct DeskTracker: Equatable, Sendable {
    public static let settleTime: TimeInterval = 600
    /// From activity to the look that follows it, so a burst of events costs one look.
    public static let activityDelay: TimeInterval = 120
    /// macOS and apps go on moving windows for a while after a display change.
    public static let arrivalDelay: TimeInterval = 20

    /// The displays as connected at a look. `changes` counts display changes, so one that left and came back between
    /// two looks is noticed too.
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

    public init() {}

    public struct Outcome: Equatable, Sendable {
        /// The arrangement to remember, or nil when it hasn't settled or nothing changed.
        public var desk: SavedDesk?
        /// When to look again without waiting for anything to happen; nil when there is nothing to wait for.
        public var next: TimeInterval?
    }

    /// `open` are the windows on screen; `existing` also holds those minimised, hidden or on another desktop.
    public mutating func look(at open: [OpenWindow], existing: Set<OpenWindow.Identity>, displays: [DisplayContext],
                              changes: Int, memory: DeskMemory, now: Date) -> Outcome {
        guard let setup = Setup(displays, changes: changes) else {
            self = DeskTracker()
            return Outcome()
        }
        let saved = memory.desk(for: setup.key)
        let arriving = self.setup != setup
        // The first look with nothing remembered at all is a new user's own arrangement.
        let trustsArrival = self.setup == nil && memory.desks.isEmpty
        if arriving {
            windows = [:]
            present = existing
            lastMove = now
            self.setup = setup
        }
        // A minimised window, or one whose app didn't answer this time, is still the window it was.
        windows = windows.filter { existing.contains($0.key) }
        observe(open, displays: displays, saved: saved, arriving: arriving, trustsArrival: trustsArrival, now: now)

        let settlesAt = lastMove.addingTimeInterval(Self.settleTime)
        let waiting = open.compactMap { $0.identity.flatMap { windows[$0] }?.since.addingTimeInterval(Self.settleTime) }
            .filter { $0 > now }
        guard settlesAt <= now else { return Outcome(next: settlesAt.timeIntervalSince(now)) }
        let next = waiting.min().map { $0.timeIntervalSince(now) }
        guard let entries = entries(open, existing: existing, displays: displays, saved: saved, now: now),
              !entries.isEmpty, entries != saved?.windows else { return Outcome(next: next) }
        return Outcome(desk: SavedDesk(displays: setup.key, windows: entries, updated: now), next: next)
    }

    private mutating func observe(_ open: [OpenWindow], displays: [DisplayContext], saved: SavedDesk?, arriving: Bool,
                                  trustsArrival: Bool, now: Date) {
        for window in open {
            guard let identity = window.identity else { continue }
            if let before = windows[identity] {
                let moved = !WindowPlace.matches(before.frame, window.frame)
                if moved { lastMove = now }
                windows[identity] = Sighting(frame: window.frame, since: moved ? now : before.since,
                                             trusted: moved || before.trusted)
                continue
            }
            let old = saved?.windows.filter { $0.place.bundleID == window.bundleID } ?? []
            let atHome = old.contains { entry in
                (entry.identity == nil || entry.identity == identity) && displays.contains {
                    $0.id.storageKey == entry.place.display && WindowPlace.matches(entry.place.frame(on: $0), window.frame)
                }
            }
            // After a restart an app may open late, still where macOS put it. Its remembered place has no number then.
            let reopened = old.contains { $0.identity == nil }
            let opened = !arriving && !present.contains(identity) && !reopened
            windows[identity] = Sighting(frame: window.frame, since: now, trusted: atHome || trustsArrival || opened)
        }
    }

    /// What to remember now, front-most first, then the entries kept from before.
    private func entries(_ open: [OpenWindow], existing: Set<OpenWindow.Identity>, displays: [DisplayContext],
                         saved: SavedDesk?, now: Date) -> [SavedDesk.Window]? {
        var placed: [SavedDesk.Window] = []
        for window in open {
            guard let identity = window.identity, let sighting = windows[identity], sighting.trusted,
                  now.timeIntervalSince(sighting.since) >= Self.settleTime,
                  let display = DisplayResolver.display(containing: window.frame, in: displays),
                  let place = WindowPlace(bundleID: window.bundleID, frame: window.frame, on: display) else { continue }
            placed.append(SavedDesk.Window(place: place, identity: identity))
        }
        let taken = Set(placed.compactMap(\.identity)), apps = Set(placed.map(\.place.bundleID))
        let kept = (saved?.windows ?? []).filter { entry in
            guard let identity = entry.identity else { return !apps.contains(entry.place.bundleID) }
            return !taken.contains(identity) && existing.contains(identity)
        }
        // Unchanged places keep their old numbers, so rounding never rewrites the file.
        let result = (placed + kept).prefix(DeskMemory.windowCapacity).map { entry in
            saved?.windows.first { old in
                old.identity == entry.identity && old.place.bundleID == entry.place.bundleID
                    && old.place.display == entry.place.display && near(old.place.rect, entry.place.rect)
            } ?? entry
        }
        // Order alone (which window is in front) isn't a new arrangement.
        guard let saved, result.count == saved.windows.count, result.allSatisfy(saved.windows.contains) else { return result }
        return saved.windows
    }

    private func near(_ a: UnitRect, _ b: UnitRect) -> Bool {
        let limit = 0.002
        return abs(a.x - b.x) < limit && abs(a.y - b.y) < limit
            && abs(a.width - b.width) < limit && abs(a.height - b.height) < limit
    }
}
