import Foundation
import os

/// Shared by producers and the window actor. Locks protect small snapshots, never an AX call or suspension.
final class WindowMutationContext: @unchecked Sendable {
    struct Ticket: Sendable {
        let topology: WindowTopology
        let topologyVersion: UInt64
        let workspaceVersions: [String: UInt64]
        let workspaces: [String: UInt64]
        /// Bumped per display by an explicit layout (Tile, a placement, a hand change) and by a Space switch whose
        /// identity can't be read: automatic work queued before it must not act after it.
        var layoutEpochs: [String: UInt64] = [:]
        /// Bumped per display by a newer command or Undo only, so a command that has to stop can say which it was.
        var overrides: [String: UInt64] = [:]
    }
    struct Change {
        let ready: Bool
        let topology: Bool
        let displays: Set<String>
        let workspaces: [String: UInt64]
    }
    private struct State {
        var topology: WindowTopology
        var topologyVersion: UInt64 = 0
        var workspaceVersions: [String: UInt64] = [:]
        var workspaces: [String: UInt64]
        /// A notification already invalidated these displays. Learning their new IDs completes that change.
        var awaitingSpaceID: Set<String> = []
        var requestedSample: UInt64 = 0
        var completedSample: UInt64 = 0
        var pendingSpaceNotification = false
        var lastSample: ContinuousClock.Instant = .now
        var pendingTopology = false
        /// The topology the last `consumeChanges` saw: a sample that strays and comes back (display sleep) is no change.
        var consumedTopology: WindowTopology
        var layoutEpochs: [String: UInt64] = [:]
        var overrides: [String: UInt64] = [:]
        var pendingDisplays: Set<String> = []
        /// Displays marked only because the topology strayed from the last consumed one: cleared if it comes back.
        var strayDisplays: Set<String> = []
    }
    private let state: OSAllocatedUnfairLock<State>
    private let sampling = OSAllocatedUnfairLock(initialState: ())
    private let fallbackInterval: Duration
    private let topologyReader: @Sendable () -> WindowTopology
    private let workspaceReader: @Sendable (WindowTopology) -> [String: UInt64]?

    init(topology: @escaping @Sendable () -> WindowTopology = WindowTopology.system,
         workspaces: (@Sendable () -> [String: UInt64]?)? = nil,
         initialTopology: WindowTopology? = nil, fallbackInterval: Duration = .milliseconds(250)) {
        self.fallbackInterval = fallbackInterval
        topologyReader = topology
        let readSpaces: @Sendable (WindowTopology) -> [String: UInt64]?
        if let workspaces { readSpaces = { _ in workspaces() } }
        else { readSpaces = SPI.activeWorkspaceIDs(in:) }
        workspaceReader = readSpaces
        let first = initialTopology ?? topology(), spaces = readSpaces(first)
        state = OSAllocatedUnfairLock(initialState: State(topology: first, workspaces: spaces ?? [:], consumedTopology: first))
    }

    func capture() -> Ticket {
        refresh(blocking: true)
        return snapshot()
    }

    /// Captures event ordering without sampling WindowServer in the AX callback.
    func snapshot() -> Ticket {
        state.withLock { Ticket(topology: $0.topology, topologyVersion: $0.topologyVersion,
                                      workspaceVersions: $0.workspaceVersions, workspaces: $0.workspaces,
                                      layoutEpochs: $0.layoutEpochs, overrides: $0.overrides) }
    }

    func isCurrent(_ ticket: Ticket, on displays: Set<String>, refreshSpaces: Bool = false) -> Bool {
        if refreshSpaces { refresh(blocking: true) }
        return state.withLock { state in
            state.requestedSample == state.completedSample && ticket.topologyVersion == state.topologyVersion
                && displays.allSatisfy { state.topology.keys.contains($0)
                    && ticket.workspaceVersions[$0, default: 0] == state.workspaceVersions[$0, default: 0] }
        }
    }

    /// True when a newer command or Undo has taken one of `displays` since `ticket`, rather than the display or Space
    /// having changed.
    func isOvertaken(_ ticket: Ticket, on displays: Set<String>) -> Bool {
        state.withLock { state in displays.contains { ticket.overrides[$0, default: 0] != state.overrides[$0, default: 0] } }
    }

    func invalidateTopology(spaceNotification: Bool = false) {
        state.withLock {
            $0.requestedSample &+= 1
            $0.pendingSpaceNotification = $0.pendingSpaceNotification || spaceNotification
        }
    }

    /// A busy reader cannot consume an invalidation. The caller retries once the in-flight read has left.
    func consumeChanges(spaceNotification: Bool) -> Change {
        if spaceNotification { invalidateTopology(spaceNotification: true) }
        refresh(blocking: false)
        return state.withLock { state in
            guard state.requestedSample == state.completedSample else {
                return Change(ready: false, topology: false, displays: [], workspaces: state.workspaces)
            }
            let change = Change(ready: true, topology: state.pendingTopology, displays: state.pendingDisplays,
                                workspaces: state.workspaces)
            state.pendingTopology = false
            state.consumedTopology = state.topology
            state.pendingDisplays = []
            state.strayDisplays = []
            return change
        }
    }

    /// Undo: automatic work queued on these displays must not redo what was just undone.
    func supersedeLayouts(on displays: Set<String>) {
        // The version too: work that already passed its epoch check (a join mid-read) fails `isCurrent` before it moves.
        state.withLock { state in
            for key in displays {
                state.layoutEpochs[key, default: 0] += 1
                state.overrides[key, default: 0] += 1
                state.workspaceVersions[key, default: 0] += 1
            }
        }
    }

    func invalidateLayouts(on displays: Set<String>) {
        state.withLock { state in
            for key in displays { state.workspaceVersions[key, default: 0] += 1 }
        }
    }

    /// An explicit layout command supersedes older automatic work on those displays only.
    func overridingLayouts(_ ticket: Ticket, on displays: Set<String>, validating relevant: Set<String>? = nil) -> Ticket? {
        refresh(blocking: true)
        return state.withLock { state in
            let keys = relevant ?? displays
            guard state.requestedSample == state.completedSample, ticket.topologyVersion == state.topologyVersion,
                  keys.allSatisfy({ state.topology.keys.contains($0)
                    && ticket.workspaceVersions[$0, default: 0] == state.workspaceVersions[$0, default: 0] }) else { return nil }
            var versions = ticket.workspaceVersions, overrides = ticket.overrides
            for key in displays {
                state.workspaceVersions[key, default: 0] += 1
                state.layoutEpochs[key, default: 0] += 1
                state.overrides[key, default: 0] += 1
                versions[key] = state.workspaceVersions[key]
                overrides[key] = state.overrides[key]
            }
            return Ticket(topology: ticket.topology, topologyVersion: ticket.topologyVersion,
                          workspaceVersions: versions, workspaces: ticket.workspaces, layoutEpochs: state.layoutEpochs,
                          overrides: overrides)
        }
    }

    /// A column change made inside the current gesture accepts its new layout version, not a new Space/topology.
    func acceptingLayoutChange(_ ticket: Ticket, on displays: Set<String>) -> Ticket? {
        refresh(blocking: true)
        return state.withLock { state in
            guard state.requestedSample == state.completedSample, ticket.topologyVersion == state.topologyVersion,
                  displays.allSatisfy({ ticket.workspaces[$0] == state.workspaces[$0]
                      && ticket.layoutEpochs[$0, default: 0] == state.layoutEpochs[$0, default: 0] }) else { return nil }
            var versions = ticket.workspaceVersions
            for key in displays { versions[key] = state.workspaceVersions[key, default: 0] }
            return Ticket(topology: ticket.topology, topologyVersion: ticket.topologyVersion,
                          workspaceVersions: versions, workspaces: ticket.workspaces, layoutEpochs: ticket.layoutEpochs,
                          overrides: ticket.overrides)
        }
    }

    private func refresh(blocking: Bool) {
        // Turns without a notification use an inexpensive snapshot until the fallback expires.
        // This runs on demand, so there is no sampling timer when Tessera is idle.
        let needsSample = state.withLock {
            $0.completedSample != $0.requestedSample || .now - $0.lastSample >= fallbackInterval
        }
        guard needsSample else { return }
        // Never make an input callback wait behind a worker's WindowServer query. Pending samples
        // keep validation closed until the worker publishes its result.
        if blocking && !Thread.isMainThread {
            sampling.withLock { _ in performSample() }
        } else {
            sampling.withLockIfAvailable { _ in performSample() }
        }
    }

    private func performSample() {
        for _ in 0..<3 {
            let request = state.withLock { state -> UInt64? in
                guard state.completedSample != state.requestedSample
                    || .now - state.lastSample >= fallbackInterval else { return nil }
                // Only notifications invalidate pending work. A routine fallback read can overlap
                // another window's write in the same batch, which still owns its current ticket.
                return state.requestedSample
            }
            guard let request else { return }
            let topology = topologyReader()
            let workspaceIDs = workspaceReader(topology)
            let committed = state.withLock { state -> Bool in
                // This sample may have started before a Space/display event. Re-sample the newer request.
                guard state.requestedSample == request else { return false }
                state.completedSample = request
                state.lastSample = .now
                if topology != state.topology {
                    let touched = state.topology.keys.union(topology.keys)
                    if topology == state.consumedTopology {
                        // Back to what was last consumed (display sleep): nothing changed after all.
                        state.pendingDisplays.subtract(state.strayDisplays)
                        state.strayDisplays = []
                    } else {
                        state.strayDisplays.formUnion(touched.subtracting(state.pendingDisplays))
                        state.pendingDisplays.formUnion(touched)
                    }
                    state.topology = topology
                    state.topologyVersion += 1
                    state.pendingTopology = topology != state.consumedTopology
                } else {
                    // Refresh non-structural metadata (such as updated visibleBounds) without invalidating tickets.
                    state.topology = topology
                }
                // Without a notification a missing entry is inconclusive. After one, hide the old ID
                // and invalidate once, even when only part of the Space map could be read.
                let keys = topology.keys
                state.awaitingSpaceID.formIntersection(keys)
                state.workspaces = state.workspaces.filter { keys.contains($0.key) }
                for key in keys {
                    if let id = workspaceIDs?[key] {
                        let previous = state.workspaces.updateValue(id, forKey: key)
                        let recovering = state.awaitingSpaceID.remove(key) != nil
                        guard previous != id, !recovering || state.pendingSpaceNotification else { continue }
                    } else {
                        guard state.pendingSpaceNotification else { continue }
                        state.workspaces[key] = nil
                        state.awaitingSpaceID.insert(key)
                        state.layoutEpochs[key, default: 0] += 1
                    }
                    state.workspaceVersions[key, default: 0] += 1
                    state.pendingDisplays.insert(key)
                }
                state.pendingSpaceNotification = false
                pruneStaleDisplays(&state)
                return true
            }
            if committed { return }
        }
    }

    private func pruneStaleDisplays(_ state: inout State) {
        let keep = state.topology.keys.union(state.consumedTopology.keys)
        if state.workspaceVersions.count > 64 { state.workspaceVersions = state.workspaceVersions.filter { keep.contains($0.key) } }
        if state.layoutEpochs.count > 64 { state.layoutEpochs = state.layoutEpochs.filter { keep.contains($0.key) } }
        if state.overrides.count > 64 { state.overrides = state.overrides.filter { keep.contains($0.key) } }
    }
}

enum WindowMutationScope {
    @TaskLocal static var ticket: WindowMutationContext.Ticket?
    /// Set around a move nobody asked for; nil for the user's own commands.
    @TaskLocal static var handPause: HandPause?
    /// Set around the user's own commands; nil for a move nobody asked for.
    @TaskLocal static var placed: PlacedWindows?
    /// Set around the move that finishes a drag, so Undo puts the window back where it was before the drag.
    @TaskLocal static var handDrag: HandDrag?
}
