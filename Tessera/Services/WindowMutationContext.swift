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
    }
    struct Change {
        let topology: Bool
        let displays: Set<String>
        let workspaces: [String: UInt64]
    }
    private struct State {
        var topology: WindowTopology
        var topologyVersion: UInt64 = 0
        var workspaceVersions: [String: UInt64] = [:]
        var workspaces: [String: UInt64]
        var trustworthySpaces: Bool
        var pendingTopology = false
        /// The topology the last `consumeChanges` saw: a sample that strays and comes back (display sleep) is no change.
        var consumedTopology: WindowTopology
        var layoutEpochs: [String: UInt64] = [:]
        var pendingDisplays: Set<String> = []
        /// Displays marked only because the topology strayed from the last consumed one: cleared if it comes back.
        var strayDisplays: Set<String> = []
    }
    private let state: OSAllocatedUnfairLock<State>
    private let sampling = OSAllocatedUnfairLock(initialState: ())
    private let topologyReader: @Sendable () -> WindowTopology
    private let workspaceReader: @Sendable (WindowTopology) -> [String: UInt64]?

    init(topology: @escaping @Sendable () -> WindowTopology = WindowTopology.system,
         workspaces: (@Sendable () -> [String: UInt64]?)? = nil,
         initialTopology: WindowTopology? = nil) {
        topologyReader = topology
        let readSpaces: @Sendable (WindowTopology) -> [String: UInt64]?
        if let workspaces { readSpaces = { _ in workspaces() } }
        else { readSpaces = SPI.activeWorkspaceIDs(in:) }
        workspaceReader = readSpaces
        let first = initialTopology ?? topology(), spaces = readSpaces(first)
        state = OSAllocatedUnfairLock(initialState: State(topology: first, workspaces: spaces ?? [:],
            trustworthySpaces: spaces.map { first.keys.isSubset(of: Set($0.keys)) } ?? false, consumedTopology: first))
    }

    func capture() -> Ticket {
        refresh(spaces: true)
        return snapshot()
    }

    /// Captures event ordering without sampling WindowServer in the AX callback.
    func snapshot() -> Ticket {
        state.withLock { Ticket(topology: $0.topology, topologyVersion: $0.topologyVersion,
                                      workspaceVersions: $0.workspaceVersions, workspaces: $0.workspaces,
                                      layoutEpochs: $0.layoutEpochs) }
    }

    func isCurrent(_ ticket: Ticket, on displays: Set<String>, refreshSpaces: Bool = false) -> Bool {
        refresh(spaces: refreshSpaces)
        return state.withLock { state in
            ticket.topologyVersion == state.topologyVersion
                && displays.allSatisfy { state.topology.keys.contains($0)
                    && ticket.workspaceVersions[$0, default: 0] == state.workspaceVersions[$0, default: 0] }
        }
    }

    /// A real notification invalidates work conservatively when Space identity is unavailable.
    func consumeChanges(spaceNotification: Bool) -> Change {
        refresh(spaces: true)
        return state.withLock { state in
            if spaceNotification, !state.trustworthySpaces {
                for key in state.topology.keys {
                    state.workspaceVersions[key, default: 0] += 1
                    state.layoutEpochs[key, default: 0] += 1
                }
                state.pendingDisplays.formUnion(state.topology.keys)
            }
            let change = Change(topology: state.pendingTopology, displays: state.pendingDisplays,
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
        refresh(spaces: true)
        return state.withLock { state in
            let keys = relevant ?? displays
            guard ticket.topologyVersion == state.topologyVersion,
                  keys.allSatisfy({ state.topology.keys.contains($0)
                    && ticket.workspaceVersions[$0, default: 0] == state.workspaceVersions[$0, default: 0] }) else { return nil }
            var versions = ticket.workspaceVersions
            for key in displays {
                state.workspaceVersions[key, default: 0] += 1
                state.layoutEpochs[key, default: 0] += 1
                versions[key] = state.workspaceVersions[key]
            }
            return Ticket(topology: ticket.topology, topologyVersion: ticket.topologyVersion,
                          workspaceVersions: versions, workspaces: ticket.workspaces, layoutEpochs: state.layoutEpochs)
        }
    }

    /// A column change made inside the current gesture accepts its new layout version, not a new Space/topology.
    func acceptingLayoutChange(_ ticket: Ticket, on displays: Set<String>) -> Ticket? {
        refresh(spaces: true)
        return state.withLock { state in
            guard ticket.topologyVersion == state.topologyVersion,
                  displays.allSatisfy({ ticket.workspaces[$0] == state.workspaces[$0] }) else { return nil }
            var versions = ticket.workspaceVersions
            for key in displays { versions[key] = state.workspaceVersions[key, default: 0] }
            return Ticket(topology: ticket.topology, topologyVersion: ticket.topologyVersion,
                          workspaceVersions: versions, workspaces: ticket.workspaces, layoutEpochs: ticket.layoutEpochs)
        }
    }

    private func refresh(spaces: Bool) {
        // Serial sampling prevents an older concurrent sample from replacing a newer one. A caller that finds a sample
        // already under way uses its result instead of queueing behind it: the readers call into WindowServer
        // (SkyLight), which is slow exactly during display and Space changes, and the main thread must not wait on them.
        sampling.withLockIfAvailable { _ in
            let topology = topologyReader()
            let workspaceIDs = spaces ? workspaceReader(topology) : nil
            state.withLock { state in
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
                }
                // A failed Space read (common mid-transition) keeps the last map: treating it as "no Spaces" would
                // invalidate every display now and again on the next good read. Notifications still invalidate
                // conservatively while it is untrustworthy (`consumeChanges`).
                if spaces, let next = workspaceIDs {
                    for key in Set(state.workspaces.keys).union(next.keys) where state.workspaces[key] != next[key] {
                        state.workspaceVersions[key, default: 0] += 1
                        state.pendingDisplays.insert(key)
                    }
                    state.workspaces = next
                    state.trustworthySpaces = topology.keys.isSubset(of: Set(next.keys))
                } else if spaces {
                    state.trustworthySpaces = false
                }
            }
        }
    }
}

enum WindowMutationScope {
    @TaskLocal static var ticket: WindowMutationContext.Ticket?
}
