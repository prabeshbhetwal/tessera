import CoreGraphics

/// Why a remembered window was left alone. Each case names the app by bundle identifier.
public enum PlaceSkip: Equatable, Hashable, Sendable {
    case notOpen(String)
    /// The app is running, but has no window here to move: closed, minimised, hidden, full screen or on another desktop.
    case noWindow(String)
    /// The app has other windows here, but not as many as were remembered.
    case fewerWindows(String)
    case displayMissing(String)
    /// More than one window could be the one that was remembered.
    case unsure(String)
    /// The app kept its window where it was.
    case refused(String)
    /// The window was moved while Tessera was getting ready to: the person’s hand wins.
    case held(String)

    public var bundleID: String {
        switch self {
        case .notOpen(let id), .noWindow(let id), .fewerWindows(let id), .displayMissing(let id), .unsure(let id),
             .refused(let id), .held(let id): id
        }
    }
}

/// Which windows go where, and what is left alone.
public struct ArrangePlan: Equatable, Sendable {
    public struct Move: Equatable, Sendable {
        /// Index into the windows the plan was made from.
        public let window: Int
        public let goal: CGRect
        /// `DisplayID.storageKey` of the connected display it goes to.
        public let display: String
    }

    public internal(set) var moves: [Move] = []
    /// Windows already in their place.
    public internal(set) var settled: [Int] = []
    public internal(set) var skips: [PlaceSkip] = []
    /// Remembered windows that are minimised, hidden, full screen or on another desktop. They are left there.
    public internal(set) var away = 0

    /// Every remembered window is here and in its place.
    var isInPlace: Bool { moves.isEmpty && skips.isEmpty && away == 0 }

    /// Nothing to move.
    public init() {}

    /// A named layout. An app's windows are interchangeable: one already in a place keeps it, then the front-most
    /// windows take the places left, each the nearest one. Windows the layout doesn't mention stay where they are.
    /// `windows` is front-most first; `running` holds the bundle identifiers of running apps. Apps in `excluding` are
    /// left alone, but still count towards how many displays the layout uses.
    public static func layout(_ places: [WindowPlace], windows: [OpenWindow], displays: [DisplayContext],
                              running: Set<String>, excluding: Set<String> = []) -> ArrangePlan {
        var plan = ArrangePlan()
        let resolve = resolver(places, displays)
        var goals: [String: [(CGRect, DisplayContext)]] = [:]
        var homeless = Set<String>()
        let wanted = places.filter { !excluding.contains($0.bundleID) }
        for place in wanted {
            if let display = resolve(place.display) {
                goals[place.bundleID, default: []].append((place.frame(on: display), display))
            } else {
                plan.skips.append(.displayMissing(place.bundleID))
                homeless.insert(place.bundleID)
            }
        }
        for bundleID in ordered(wanted.map(\.bundleID)) {
            var left = goals[bundleID] ?? []
            var free = windows.indices.filter { windows[$0].bundleID == bundleID }
            for window in free {
                guard let goal = left.firstIndex(where: { WindowPlace.matches(windows[window].frame, $0.0) }) else { continue }
                plan.settled.append(window)
                left.remove(at: goal)
                free.removeAll { $0 == window }
            }
            // Any window left may be the one that belongs on the missing display.
            if homeless.contains(bundleID), !free.isEmpty {
                plan.skips += left.map { _ in .unsure(bundleID) }
                continue
            }
            let hasWindows = windows.contains { $0.bundleID == bundleID }
            free = Array(free.prefix(left.count))
            while !free.isEmpty {
                let pairs = free.flatMap { window in left.indices.map { (window, $0) } }
                guard let (window, goal) = pairs.min(by: {
                    distance(windows[$0.0].frame, left[$0.1].0) < distance(windows[$1.0].frame, left[$1.1].0)
                }) else { break }
                plan.moves.append(Move(window: window, goal: left[goal].0, display: left[goal].1.id.storageKey))
                left.remove(at: goal)
                free.removeAll { $0 == window }
            }
            let reason: PlaceSkip = hasWindows ? .fewerWindows(bundleID)
                : running.contains(bundleID) ? .noWindow(bundleID) : .notOpen(bundleID)
            plan.skips += left.map { _ in reason }
        }
        return plan
    }

    /// Restore My Desk. A window goes back only when it is certainly the one remembered. While the app that had it is
    /// still running, that takes the same window number. Once the app has started again, it takes one window then and one
    /// window now. `away` are windows that exist but aren't here: minimised, hidden, full screen or on another desktop.
    /// `several` holds apps that have such windows, so their only window here isn't their only window. `starts` holds
    /// when each running process started.
    public static func desk(_ saved: [SavedDesk.Window], windows: [OpenWindow], displays: [DisplayContext],
                            running: Set<String>, starts: [Int32: Double], away: Set<OpenWindow.Identity> = [],
                            several: Set<String> = []) -> ArrangePlan {
        var plan = ArrangePlan()
        let resolve = resolver([], displays)
        var free = Set(windows.indices)
        var matched: [Int: Int] = [:]
        for (index, entry) in saved.enumerated() where entry.isRunning(starts) {
            guard let window = free.first(where: {
                windows[$0].identity == entry.identity && windows[$0].bundleID == entry.place.bundleID
            }) else { continue }
            matched[index] = window
            free.remove(window)
        }
        for (index, entry) in saved.enumerated() {
            let bundleID = entry.place.bundleID, isRunning = entry.isRunning(starts)
            if matched[index] == nil, isRunning, entry.identity.map(away.contains) == true {
                plan.away += 1
                continue
            }
            let candidates = windows.indices.filter { windows[$0].bundleID == bundleID }
            if matched[index] == nil, !candidates.isEmpty {
                // Every window here is another one that was remembered, so this one has closed.
                if candidates.allSatisfy({ !free.contains($0) }) {
                    plan.skips.append(.fewerWindows(bundleID))
                    continue
                }
                // Without both start times there is no telling whether this is the same process.
                let mayBeRunning = entry.identity.map { old in
                    (entry.started == nil || starts[old.pid] == nil) && candidates.contains { windows[$0].identity?.pid == old.pid }
                } ?? false
                guard !isRunning, !mayBeRunning, candidates.count == 1, !several.contains(bundleID),
                      saved.filter({ $0.place.bundleID == bundleID }).count == 1 else {
                    plan.skips.append(.unsure(bundleID))
                    continue
                }
                matched[index] = candidates[0]
            }
            guard let window = matched[index] else {
                plan.skips.append(running.contains(bundleID) ? .noWindow(bundleID) : .notOpen(bundleID))
                continue
            }
            guard let display = resolve(entry.place.display) else {
                plan.skips.append(.displayMissing(bundleID))
                continue
            }
            let goal = entry.place.frame(on: display)
            if WindowPlace.matches(windows[window].frame, goal) {
                plan.settled.append(window)
            } else {
                plan.moves.append(Move(window: window, goal: goal, display: display.id.storageKey))
            }
        }
        return plan
    }

    /// Finds a saved display among the connected ones. A layout that only ever used one display also fits the only
    /// display connected, so a layout saved at the office still works on a different single screen.
    private static func resolver(_ places: [WindowPlace], _ displays: [DisplayContext]) -> (String) -> DisplayContext? {
        let only = displays.count == 1 && Set(places.map(\.display)).count == 1 ? displays.first : nil
        return { key in
            DisplayResolver.resolve(.id(key), displays: displays, windowFrame: nil, cursor: .zero) ?? only
        }
    }

    private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.maxX - b.maxX) + abs(a.maxY - b.maxY)
    }

    private static func ordered(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }
}
