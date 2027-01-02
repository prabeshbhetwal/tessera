import AppKit
import TesseraCore

typealias ManagedWindowGroup = [(window: WindowRef, frame: CGRect)]

/// Runtime ownership, separate from persisted app-multiset layout memory.
@MainActor
final class SplitWorkspaceStore {
    struct Key: Hashable, Sendable {
        let display: String
        let space: UInt64?
    }
    struct Restore: Equatable {
        let window: WindowRef
        let others: [WindowRef]
        let rejoin: Bool
        var restored = false
    }
    struct Recovery {
        var group: ManagedWindowGroup
        let topology: WindowTopology
        let baselineAt: ContinuousClock.Instant
        let minimised: Bool
        var batch: Int?
        /// Evidence from the original group, even if some survivors have since moved in this batch.
        var background: [CGWindowID: BackgroundWindow] = [:]
        var obstructionDeadline: ContinuousClock.Instant?
        func frames(in current: WindowTopology) -> ManagedWindowGroup {
            projectManagedFrames(group, from: topology, into: current)
        }
    }
    struct BackgroundWindow: Equatable {
        let pid: pid_t
        let frame: CGRect
        let coveringMembers: Set<CGWindowID>
        var visibleThroughGap = false
    }
    struct ReopenedReservation {
        let window: WindowRef
        let previous: WindowRef
        let frame: CGRect
    }
    struct Record {
        var group: ManagedWindowGroup
        var reserved: ManagedWindowGroup = []
        var closedReservations: [WindowRef] = []
        var topology: WindowTopology
        var baselineAt: ContinuousClock.Instant
        /// Keeps the 32 apps closed last. One that only lost a window it left is no newer for it.
        var closedOutOf: [String: [WindowRef]] = [:] {
            didSet {
                let renewed = closedOutOf.filter { app, others in
                    oldValue[app].map { before in !others.allSatisfy(before.contains) } ?? true
                }.keys.sorted()
                let kept = closedOrder.filter { closedOutOf[$0] != nil && !renewed.contains($0) } + renewed
                for app in kept.dropLast(32) { closedOutOf[app] = nil }
                closedOrder = Array(kept.suffix(32))
            }
        }
        /// The apps in `closedOutOf`, the longest closed first.
        private(set) var closedOrder: [String] = []
        var restores: [Restore] = []
        var recoveryPending = false
        var recovery: Recovery?
        var obstructedClose: SplitWatchers.ObstructedClose?
        var pendingMinimised = false
        var retryAfter: ContinuousClock.Instant?
        var recoveryRetries = 0
        /// Where the recovery last saw the windows left; nil while Tessera is moving them, and once it is over.
        var survivors: (group: ManagedWindowGroup, topology: WindowTopology)?
        var focusPaused = false
        var revision: UInt64 = 0
        var updated: Date
        var backgroundWindows: [CGWindowID: BackgroundWindow] = [:]

        var members: ManagedWindowGroup {
            group + reserved.filter { entry in !group.contains { $0.window == entry.window } }
        }

        func frames(in current: WindowTopology) -> ManagedWindowGroup {
            project(members, into: current)
        }
        func project(_ entries: ManagedWindowGroup, into current: WindowTopology) -> ManagedWindowGroup {
            projectManagedFrames(entries, from: topology, into: current)
        }

        func reopenedReservations(for joined: ManagedWindowGroup, into current: WindowTopology) -> [ReopenedReservation] {
            var available = project(reserved.filter { closedReservations.contains($0.window) }, into: current)
            guard !available.isEmpty else { return [] }
            var result: [ReopenedReservation] = []
            // Keep an exact window match ahead of app matches when two siblings arrive together.
            let exact = joined.filter { entry in available.contains { $0.window == entry.window } }
            for entry in exact + joined.filter({ candidate in !exact.contains { $0.window == candidate.window } }) {
                guard !restores.contains(where: { $0.window == entry.window }) else { continue }
                let index = available.firstIndex { $0.window == entry.window } ?? entry.window.bundleID.flatMap { bundle in
                    available.indices.filter { available[$0].window.bundleID == bundle }.min {
                        hypot(available[$0].frame.midX - entry.frame.midX, available[$0].frame.midY - entry.frame.midY)
                            < hypot(available[$1].frame.midX - entry.frame.midX, available[$1].frame.midY - entry.frame.midY)
                    }
                }
                guard let index else { continue }
                let slot = available.remove(at: index)
                result.append(.init(window: entry.window, previous: slot.window, frame: slot.frame))
            }
            return result
        }
    }
    private(set) var records: [Key: Record] = [:]
    private let limit: Int
    private let lifetime: TimeInterval
    private var nextRevision: UInt64 = 0
    var onEvicted: ((Record) -> Void)?

    init(limit: Int = 32, lifetime: TimeInterval = 172_800) { self.limit = limit; self.lifetime = lifetime }

    subscript(_ key: Key) -> Record? {
        get { records[key] }
        set {
            guard var value = newValue else { records[key] = nil; return }
            if !value.recoveryPending {
                value.survivors = nil
                value.recovery = nil
                value.retryAfter = nil
            }
            let old = records[key]
            let changed = old.map { $0.topology != value.topology || !sameManagedFrames($0.group, value.group)
                || !sameManagedFrames($0.reserved, value.reserved) || $0.closedReservations != value.closedReservations
                || $0.restores != value.restores || $0.recoveryPending != value.recoveryPending } ?? true
            if changed { nextRevision += 1; value.revision = nextRevision }
            else { value.revision = old?.revision ?? 0 }
            records[key] = value
        }
    }

    func remember(_ group: ManagedWindowGroup, at key: Key, topology: WindowTopology,
                  baselineAt: ContinuousClock.Instant, now: Date = Date(), retainingReservations: Bool = false) {
        var record = records[key] ?? Record(group: group, topology: topology, baselineAt: baselineAt, updated: now)
        if record.topology != topology || record.group.count != group.count
            || !record.group.allSatisfy({ member in group.contains { $0.window == member.window } }) {
            record.backgroundWindows = [:]
            record.obstructedClose = nil
        }
        record.reserved = record.project(record.reserved, into: topology)
        if !retainingReservations {
            record.reserved.removeAll { entry in group.contains { $0.window == entry.window } }
            record.closedReservations.removeAll { ref in !record.reserved.contains { $0.window == ref } }
        }
        record.group = group
        record.topology = topology
        record.baselineAt = baselineAt
        record.focusPaused = false
        record.updated = now
        self[key] = record
    }

    func setFocusPaused(_ paused: Bool, at key: Key) {
        guard var record = records[key], record.focusPaused != paused else { return }
        record.focusPaused = paused
        records[key] = record
    }

    func closedContexts(active: Set<Key>) -> [String: [String: [WindowRef]]] {
        var result: [String: [String: [WindowRef]]] = [:]
        for key in active {
            for (bundle, others) in records[key]?.closedOutOf ?? [:] { result[bundle, default: [:]][key.display] = others }
        }
        return result
    }

    func replaceClosedContexts(_ contexts: [String: [String: [WindowRef]]], active: Set<Key>) {
        for key in active where records[key] != nil {
            records[key]?.closedOutOf = contexts.reduce(into: [:]) { result, item in
                if let others = item.value[key.display], !others.isEmpty { result[item.key] = others }
            }
        }
    }

    func trackRestore(_ window: WindowRef, others: [WindowRef], at key: Key, rejoin: Bool = true) {
        for origin in Array(records.keys) where origin != key {
            self[origin]?.restores.removeAll { $0.window == window }
        }
        guard var record = records[key] else { return }
        let restore = Restore(window: window, others: others, rejoin: rejoin)
        if let index = record.restores.firstIndex(where: { $0.window == window }) {
            record.restores[index] = restore
        } else {
            record.restores.append(restore)
        }
        self[key] = record
    }

    func reserve(_ entries: ManagedWindowGroup, at key: Key, closed: [WindowRef] = []) {
        guard var record = records[key] else { return }
        for entry in entries {
            record.reserved.removeAll { $0.window == entry.window }
            record.reserved.append(entry)
            if closed.contains(entry.window), !record.closedReservations.contains(entry.window) {
                record.closedReservations.append(entry.window)
            }
        }
        self[key] = record
    }

    func consumeReserved(_ windows: [WindowRef], at key: Key) {
        guard var record = records[key] else { return }
        record.reserved.removeAll { windows.contains($0.window) }
        record.closedReservations.removeAll { windows.contains($0) }
        self[key] = record
    }

    @discardableResult
    func consumeJoin(_ windows: [WindowRef], replacing reservations: [ReopenedReservation], at key: Key) -> Bool {
        guard var record = records[key] else { return false }
        let released = windows + reservations.map(\.previous)
        record.reserved.removeAll { released.contains($0.window) }
        record.closedReservations.removeAll { released.contains($0) }
        for window in windows where !record.restores.contains(where: { $0.window == window }) {
            if let bundle = window.bundleID, !record.closedReservations.contains(where: { $0.bundleID == bundle }) {
                record.closedOutOf[bundle] = nil
            }
        }
        record.restores.removeAll { windows.contains($0.window) }
        self[key] = record
        return true
    }

    func restored(_ window: WindowRef) -> (Key, Restore)? {
        for key in Array(records.keys) {
            if let index = records[key]?.restores.firstIndex(where: { $0.window == window }) {
                self[key]?.restores[index].restored = true
                if let restore = records[key]?.restores[index] { return (key, restore) }
            }
        }
        return nil
    }

    func consumeRestores(_ windows: [WindowRef], at key: Key) {
        self[key]?.restores.removeAll { windows.contains($0.window) }
    }

    func destroyedWhileMinimised(_ window: WindowRef, retainReopen: Bool) -> Set<Key> {
        var affected: Set<Key> = []
        for key in Array(records.keys) {
            guard var record = records[key],
                  let restore = record.restores.first(where: { $0.window == window }) else { continue }
            record.restores.removeAll { $0.window == window }
            if retainReopen, restore.rejoin, let bundle = window.bundleID, !restore.others.isEmpty {
                record.closedOutOf[bundle] = restore.others
            }
            if let member = record.members.first(where: { $0.window == window }) {
                if !record.reserved.contains(where: { $0.window == window }) { record.reserved.append(member) }
                if !record.closedReservations.contains(window) { record.closedReservations.append(window) }
                record.recoveryPending = true
                record.pendingMinimised = false
                record.retryAfter = nil
                record.recoveryRetries = 0
                affected.insert(key)
            }
            record.updated = Date()
            self[key] = record
        }
        return affected
    }

    func terminated(_ pid: pid_t, retainReopen: Bool) -> Set<Key> {
        var affected: Set<Key> = []
        for key in Array(records.keys) {
            guard var record = records[key] else { continue }
            var prunedClosed = false
            for (bundle, peers) in record.closedOutOf {
                let alive = peers.filter { $0.pid != pid }
                if alive.count != peers.count {
                    prunedClosed = true
                    record.closedOutOf[bundle] = alive.isEmpty ? nil : alive
                }
            }
            let leaving = record.members.filter { $0.window.pid == pid }
            let minimised = record.restores.filter { $0.window.pid == pid }
            guard !leaving.isEmpty || !minimised.isEmpty else {
                if prunedClosed { records[key]?.closedOutOf = record.closedOutOf }
                continue
            }
            affected.insert(key)
            record.recoveryPending = record.recoveryPending || !leaving.isEmpty
            if !leaving.isEmpty { record.pendingMinimised = false; record.recoveryRetries = 0 }
            if retainReopen {
                let others = record.members.map(\.window).filter { $0.pid != pid }
                for ref in leaving.map(\.window) where !others.isEmpty {
                    if let bundle = ref.bundleID { record.closedOutOf[bundle] = others }
                }
                for restore in minimised where !restore.others.isEmpty {
                    let liveOthers = restore.others.filter { $0.pid != pid }
                    if let bundle = restore.window.bundleID, !liveOthers.isEmpty { record.closedOutOf[bundle] = liveOthers }
                }
            }
            record.restores.removeAll { $0.window.pid == pid }
            record.updated = Date()
            self[key] = record
        }
        return affected
    }

    func discardUnknown(on displays: Set<String>) {
        for key in Array(records.keys) where key.space == nil && displays.contains(key.display) { evict(key) }
    }

    /// Soft total cap: at most max(limit, active.count). Active workspaces are never evicted to satisfy the cap.
    func prune(active: Set<Key>, now: Date = Date()) {
        for key in Array(records.keys) where !active.contains(key)
            && now.timeIntervalSince(records[key]!.updated) > lifetime { evict(key) }
        while records.count > limit,
              let oldest = records.filter({ !active.contains($0.key) }).min(by: { $0.value.updated < $1.value.updated })?.key {
            evict(oldest)
        }
    }

    func removeAll() { for key in Array(records.keys) { evict(key) } }
    func remove(_ key: Key) { evict(key) }
    private func evict(_ key: Key) { if let record = records.removeValue(forKey: key) { onEvicted?(record) } }
}

private func sameManagedFrames(_ a: ManagedWindowGroup, _ b: ManagedWindowGroup) -> Bool {
    a.count == b.count && a.allSatisfy { entry in b.contains { $0.window == entry.window && $0.frame == entry.frame } }
}

private func projectManagedFrames(_ entries: ManagedWindowGroup, from old: WindowTopology, into current: WindowTopology) -> ManagedWindowGroup {
    guard old != current else { return entries }
    return entries.map { entry in
        let ax = CoordinateSpace.toAX(entry.frame, primaryHeight: old.primaryHeight)
        let frame = old.placement(ax).resolved(in: current.recoveryDisplays)
        return (entry.window, CoordinateSpace.fromAX(frame, primaryHeight: current.primaryHeight))
    }
}
