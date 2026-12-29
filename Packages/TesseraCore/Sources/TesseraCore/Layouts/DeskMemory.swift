import Foundation

/// Where windows were the last time they settled on one set of displays.
public struct SavedDesk: Codable, Equatable, Sendable {
    public struct Window: Codable, Equatable, Sendable {
        public var place: WindowPlace
        /// Process and window number. They mean nothing after a restart, so `DeskMemory.decode` drops them.
        public var pid: Int32?
        public var windowID: UInt32?

        public init(place: WindowPlace, identity: OpenWindow.Identity?) {
            self.place = place
            pid = identity?.pid
            windowID = identity?.windowID
        }

        public var identity: OpenWindow.Identity? {
            guard let pid, let windowID else { return nil }
            return OpenWindow.Identity(pid: pid, windowID: windowID)
        }
    }

    /// Sorted `DisplayID.storageKey`s.
    public var displays: [String]
    public var windows: [Window]
    public var updated: Date

    public init(displays: [String], windows: [Window], updated: Date) {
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
    /// Most recently updated first.
    public var desks: [SavedDesk]

    public static let capacity = 8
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

    public func desk(for key: [String]?) -> SavedDesk? {
        guard let key else { return nil }
        return desks.first { $0.displays == key }
    }

    /// Replaces the desk for those displays and forgets the ones unused the longest.
    public mutating func record(_ desk: SavedDesk) {
        desks.removeAll { $0.displays == desk.displays }
        desks.insert(desk, at: 0)
        desks = Array(desks.prefix(Self.capacity))
    }

    /// Reads a stored file for use now. Damaged places are dropped, and after a restart so are the window numbers.
    /// `nil` when the data isn't a desk memory this version can read.
    public static func decode(_ data: Data, session: String) -> DeskMemory? {
        guard var memory = try? JSONDecoder().decode(DeskMemory.self, from: data), memory.version == 1 else { return nil }
        memory.desks = memory.desks.prefix(capacity).compactMap { desk in
            var desk = desk
            desk.windows = desk.windows.filter(\.place.isUsable).prefix(windowCapacity).map {
                SavedDesk.Window(place: $0.place, identity: memory.session == session ? $0.identity : nil)
            }
            return desk.windows.isEmpty || desk.displays.isEmpty ? nil : desk
        }
        memory.session = session
        return memory
    }
}
