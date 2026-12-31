import CoreGraphics
import TesseraCore

/// The windows a snap onto a display has to work with, besides the one being snapped.
struct SnapNeighbours {
    let windows: ManagedWindowGroup
    /// The display's tiled group, or nil when these are only the windows in sight there.
    let cohort: ManagedWindowGroup?
    /// False when a window that may be one of them couldn't be read. The snap leaves it out; a preview shows nothing.
    let isComplete: Bool
    var reserved: [CGRect] = []
}

extension CommandExecutor {
    func snapReservations(on display: String, ticket: WindowMutationContext.Ticket) -> [CGRect] {
        let key = splitWatcher.workspaceKey(display, ticket: ticket)
        guard let record = splitWatcher.workspaceStore[key] else { return [] }
        return record.project(record.reserved, into: ticket.topology).map(\.frame)
    }

    /// A departing tile can expose a panel. Use the same evidence as a close before
    /// expanding any neighbours. This read happens on Ring open or a change, never per pointer move.
    func canFillAfterSnap(_ window: WindowRef, current: CGRect, leaving display: DisplayContext, neighbours: SnapNeighbours?,
                          ticket: WindowMutationContext.Ticket, forPreview: Bool = false) async -> Bool {
        guard ticket.topology.keys.count > 1, display.frame.contains(CGPoint(x: current.midX, y: current.midY)),
              let neighbours, neighbours.isComplete, let cohort = neighbours.cohort,
              cohort.contains(where: { $0.window == window }), neighbours.windows.count == cohort.count - 1,
              !neighbours.windows.isEmpty else { return false }
        let origin = splitWatcher.workspaceKey(display.id.storageKey, ticket: ticket)
        let read = await windows.visibleWindowsCounted(
            on: display.frame, primaryHeight: ticket.topology.primaryHeight, excluding: model.settings.tilingExcludedBundleIDs,
            retaining: cohort.map(\.window), ignoringOcclusionOf: window, forPreview: forPreview)
        let here = read.found.filter { display.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
        guard !Task.isCancelled, read.skipped == 0, neighbours.windows.allSatisfy({ peer in
            here.contains { $0.window == peer.window && WindowService.near($0.frame, peer.frame) }
        }) else { return false }
        return splitWatcher.blockingWindows(in: here, group: cohort, departed: [(window, current)],
                                            background: splitWatcher.workspaceStore[origin]?.backgroundWindows ?? [:]).isEmpty
    }

    /// Whether settings let a snap of `window` move its neighbours.
    func snapMovesNeighbours(of window: WindowRef) -> Bool {
        let settings = model.settings
        // Apps in "Never auto-tile" can still be manually placed without touching neighbours or splits.
        return settings.learnSplits && settings.splitRebalancesOnSnap
            && !(window.bundleID.map(settings.autoTileExcludedBundleIDs.contains) ?? false)
    }

    /// The windows a snap onto `display` may move: its tiled group, or, when it has none and snaps balance every
    /// display, the windows in sight. The snap and its preview both gather here; a preview reads on queues of its own.
    func snapNeighbours(of window: WindowRef, on display: DisplayContext, ticket: WindowMutationContext.Ticket,
                        forPreview: Bool = false) async -> SnapNeighbours? {
        let reserved = snapReservations(on: display.id.storageKey, ticket: ticket)
        if let cohort = splitWatcher.activeManagedCohort(on: display.id.storageKey, ticket: ticket) {
            var found: ManagedWindowGroup = [], isComplete = true
            for entry in cohort where entry.window != window {
                let read = forPreview ? await windows.previewFrame(of: entry.window, primaryHeight: ticket.topology.primaryHeight)
                    : await windows.frame(of: entry.window)
                guard let frame = read else { isComplete = false; continue }
                if display.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) { found.append((entry.window, frame)) }
            }
            return SnapNeighbours(windows: found, cohort: cohort, isComplete: isComplete, reserved: reserved)
        }
        guard model.settings.splitSnapRebalanceScope == .everyDisplay else { return nil }
        let read = await windows.visibleWindowsCounted(
            on: display.frame, primaryHeight: ticket.topology.primaryHeight,
            excluding: model.settings.tilingExcludedBundleIDs, ignoringOcclusionOf: window, forPreview: forPreview)
        return SnapNeighbours(windows: read.found.filter { $0.window != window }, cohort: nil,
                              isComplete: read.skipped == 0, reserved: reserved)
    }

    /// Reads the neighbours on `display` for `previewedNeighbours`, and what is known of the sizes `window` takes. No read
    /// runs on the main thread. The group isn't certain when a window didn't answer or Tessera is still moving one.
    func readNeighbours(of window: WindowRef, current: CGRect, on display: DisplayContext,
                        ticket: WindowMutationContext.Ticket) async -> (group: SnapSurroundings.Group, limits: WindowSizeLimits) {
        let near = await snapNeighbours(of: window, on: display, ticket: ticket, forPreview: true)
        let fills = await canFillAfterSnap(window, current: current, leaving: display, neighbours: near,
                                           ticket: ticket, forPreview: true)
        let found = near?.windows ?? []
        let limits = await windows.restingLimits(of: [(window, current)] + found)
        let group = SnapSurroundings.Group(
            neighbours: zip(found, limits?.dropFirst() ?? []).map { .init(frame: $0.frame, limits: $1) },
            isLoose: near?.cohort == nil, holdsWindow: fills, isCertain: near?.isComplete != false && limits != nil,
            reserved: near?.reserved ?? snapReservations(on: display.id.storageKey, ticket: ticket))
        return (group, limits?.first ?? WindowSizeLimits())
    }

    /// Where the neighbours end up if the window is snapped to `goal`. Works from `context` alone, so it can follow the
    /// pointer. Empty when that isn't certain: the window itself has moved, so the snap will leave them alone, a tiled group, Space or display has changed since it was read, or the
    /// Ring has changed the display's columns (`changed`), which the snap applies first.
    func previewedNeighbours(for goal: CGRect, in context: SnapPreviewContext, displays: [DisplayContext],
                             changed: Set<String>) -> [CGRect] {
        let goals = context.isInPlace ? context.surroundings.neighbourGoals(for: goal, displays: displays) : []
        guard !goals.isEmpty else { return [] }
        let current = context.surroundings.current
        let keys = Set([goal, current].compactMap {
            displays.display(at: CGPoint(x: $0.midX, y: $0.midY))?.id.storageKey
        })
        guard keys.isDisjoint(with: changed), windows.mutationContext.isCurrent(context.ticket, on: keys),
              keys.allSatisfy({ key in
                  splitWatcher.activeManagedCohort(on: key, ticket: context.ticket)?.map(\.window) == context.cohorts[key]
                      && snapReservations(on: key, ticket: context.ticket) == context.surroundings.groups[key]?.reserved
              }) else { return [] }
        return goals
    }
}
