import Foundation

/// Where windows were when they last settled on one set of displays.
public struct SavedDesk: Codable, Equatable, Identifiable, Sendable {
    public struct Window: Codable, Equatable, Sendable {
        public var place: WindowPlace
        /// Process and window number. They mean nothing after a restart, so `DeskMemory.decode` drops them.
        public var pid: Int32?
        public var windowID: UInt32?
        /// When the process started, in seconds since 1970, so a number macOS hands out again isn't taken for the same app.
        public var started: Double?

        public init(place: WindowPlace, identity: OpenWindow.Identity?, started: Double? = nil) {
            self.place = place
            pid = identity?.pid
            windowID = identity?.windowID
            self.started = identity == nil ? nil : started
        }

        public var identity: OpenWindow.Identity? {
            guard let pid, let windowID else { return nil }
            return OpenWindow.Identity(pid: pid, windowID: windowID)
        }

        /// The process that owned this window is still running. `starts` holds when each running process started.
        func isRunning(_ starts: [Int32: Double]) -> Bool {
            guard let pid, let started else { return false }
            return starts[pid] == started
        }
    }

    public var id: String
    /// Sorted `DisplayID.storageKey`s.
    public var displays: [String]
    public var windows: [Window]
    /// When this arrangement settled.
    public var updated: Date

    public init(id: String = UUID().uuidString, displays: [String], windows: [Window], updated: Date) {
        self.id = id
        self.displays = displays
        self.windows = windows
        self.updated = updated
    }
}

/// Everything Restore My Desk remembers. It has its own file on this Mac and is never part of the settings, so it
/// can't leave in an export.
public struct DeskMemory: Codable, Equatable, Sendable {
    public var version = 1
    /// Identifies the time since this Mac started. Window numbers are only good within it.
    public var session: String
    /// Most recently settled first, for every set of displays together.
    public var desks: [SavedDesk]

    /// Sets of displays.
    public static let capacity = 8
    /// Arrangements for each of them.
    public static let historyCapacity = 5
    public static let windowCapacity = 200

    public init(session: String, desks: [SavedDesk] = []) {
        self.session = session
        self.desks = desks
    }

    /// `nil` when a connected display has no stable identity, because its desk could not be found again.
    public static func key(for displays: [DisplayContext]) -> [String]? {
        guard !displays.isEmpty, !displays.contains(where: \.id.hasTransientStorageKey) else { return nil }
        return displays.map(\.id.storageKey).sorted()
    }

    /// The arrangements remembered for those displays, newest first.
    public func history(for key: [String]?) -> [SavedDesk] {
        guard let key else { return [] }
        return desks.filter { $0.displays == key }
    }

    /// Adds the desk to its displays' history. One that doesn't really differ from the newest takes its place instead.
    public mutating func record(_ desk: SavedDesk) {
        var desk = desk
        if let newest = history(for: desk.displays).first, !desk.differs(from: newest) {
            desk.id = newest.id
            desks.removeAll { $0.id == newest.id }
        }
        desks.insert(desk, at: 0)
        trim()
    }

    /// The most it keeps, however the desks got here.
    private mutating func trim() {
        var counts: [[String]: Int] = [:]
        desks = desks.filter { desk in
            guard counts[desk.displays] != nil || counts.count < Self.capacity else { return false }
            counts[desk.displays, default: 0] += 1
            return counts[desk.displays, default: 0] <= Self.historyCapacity
        }
    }

    /// Reads a stored file for use now. Damaged places are dropped, and after a restart so are the window numbers.
    /// `nil` when the data isn't a desk memory this version can read.
    public static func decode(_ data: Data, session: String) -> DeskMemory? {
        guard var memory = try? JSONDecoder().decode(DeskMemory.self, from: data), memory.version == 1 else { return nil }
        var ids = Set<String>()
        memory.desks = memory.desks.compactMap { desk in
            var desk = desk
            desk.windows = desk.windows.filter(\.place.isUsable).prefix(windowCapacity).map {
                memory.session == session ? $0 : SavedDesk.Window(place: $0.place, identity: nil)
            }
            return desk.windows.isEmpty || desk.displays.isEmpty || !ids.insert(desk.id).inserted ? nil : desk
        }
        memory.session = session
        memory.trim()
        return memory
    }
}
