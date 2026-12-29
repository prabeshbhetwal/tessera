import CoreGraphics
import TesseraCore

/// The windows a snap onto a display has to work with, besides the one being snapped.
struct SnapNeighbours {
    let windows: ManagedWindowGroup
    /// The display's tiled group, or nil when these are only the windows in sight there.
    let cohort: ManagedWindowGroup?
    /// False when a window that may be one of them couldn't be read. The snap leaves it out; a preview shows nothing.
    let isComplete: Bool
}

extension CommandExecutor {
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
        if let cohort = splitWatcher.activeManagedCohort(on: display.id.storageKey, ticket: ticket) {
            var found: ManagedWindowGroup = [], isComplete = true
            for entry in cohort where entry.window != window {
                let read = forPreview ? await windows.previewFrame(of: entry.window, primaryHeight: ticket.topology.primaryHeight)
                    : await windows.frame(of: entry.window)
                guard let frame = read else { isComplete = false; continue }
                if display.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) { found.append((entry.window, frame)) }
            }
            return SnapNeighbours(windows: found, cohort: cohort, isComplete: isComplete)
        }
        guard model.settings.splitSnapRebalanceScope == .everyDisplay else { return nil }
        let read = await windows.visibleWindowsCounted(
            on: display.frame, primaryHeight: ticket.topology.primaryHeight,
            excluding: model.settings.tilingExcludedBundleIDs, ignoringOcclusionOf: window, forPreview: forPreview)
        return SnapNeighbours(windows: read.found.filter { $0.window != window }, cohort: nil, isComplete: read.skipped == 0)
    }

    /// Reads the neighbours on `display` for `previewedNeighbours`, and what is known of the sizes `window` takes. No read
    /// runs on the main thread. The group isn't certain when a window didn't answer or Tessera is still moving one.
    func readNeighbours(of window: WindowRef, current: CGRect, on display: DisplayContext,
                        ticket: WindowMutationContext.Ticket) async -> (group: SnapSurroundings.Group, limits: WindowSizeLimits) {
        let near = await snapNeighbours(of: window, on: display, ticket: ticket, forPreview: true)
        let found = near?.windows ?? []
        let limits = await windows.restingLimits(of: [(window, current)] + found)
        let group = SnapSurroundings.Group(
            neighbours: zip(found, limits?.dropFirst() ?? []).map { .init(frame: $0.frame, limits: $1) },
            isLoose: near?.cohort == nil, holdsWindow: near?.cohort?.contains { $0.window == window } ?? false,
            isCertain: near?.isComplete != false && limits != nil)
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
              }) else { return [] }
        return goals
    }
}
