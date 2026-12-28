import AppKit
import TesseraCore

/// What the neighbour preview read when the Ring opened, and which tiled groups it read, to notice when one changes.
struct SnapPreviewContext {
    let window: WindowRef
    let ticket: WindowMutationContext.Ticket
    var surroundings: SnapSurroundings
    var cohorts: [String: [WindowRef]] = [:]
}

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
    /// display, the windows in sight. The snap and its preview both gather here.
    func snapNeighbours(of window: WindowRef, on display: DisplayContext, ticket: WindowMutationContext.Ticket,
                        frame: (WindowRef) async -> CGRect?) async -> SnapNeighbours? {
        if let cohort = splitWatcher.activeManagedCohort(on: display.id.storageKey, ticket: ticket) {
            var found: ManagedWindowGroup = [], isComplete = true
            for entry in cohort where entry.window != window {
                guard let frame = await frame(entry.window) else { isComplete = false; continue }
                if display.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) { found.append((entry.window, frame)) }
            }
            return SnapNeighbours(windows: found, cohort: cohort, isComplete: isComplete)
        }
        guard model.settings.splitSnapRebalanceScope == .everyDisplay else { return nil }
        let read = await windows.visibleWindowsCounted(
            on: display.frame, primaryHeight: ticket.topology.primaryHeight,
            excluding: model.settings.tilingExcludedBundleIDs, ignoringOcclusionOf: window)
        return SnapNeighbours(windows: read.found.filter { $0.window != window }, cohort: nil, isComplete: read.skipped == 0)
    }

    /// Reads the windows around `window` once, for `previewedNeighbours`. `update` gets the result after each of
    /// `displays`, so the first one can be shown while another is still being read. No read runs on the main thread.
    func readSnapSurroundings(of window: WindowRef, current: CGRect, displays: [DisplayContext],
                              ticket: WindowMutationContext.Ticket, update: (SnapPreviewContext) -> Void) async {
        guard snapMovesNeighbours(of: window), let limits = await windows.restingLimits(of: [window])?.first else { return }
        let height = ticket.topology.primaryHeight
        var context = SnapPreviewContext(window: window, ticket: ticket,
                                         surroundings: SnapSurroundings(current: current, limits: limits))
        for display in displays where ticket.topology.contains(display) {
            let near = await snapNeighbours(of: window, on: display, ticket: ticket) { [windows] in
                await windows.previewFrame(of: $0, primaryHeight: height)
            }
            let found = near?.windows ?? []
            let limits = await windows.restingLimits(of: found.map(\.window))
            guard !Task.isCancelled else { return }
            let key = display.id.storageKey
            context.cohorts[key] = near?.cohort?.map(\.window)
            context.surroundings.groups[key] = SnapSurroundings.Group(
                neighbours: zip(found, limits ?? []).map { .init(frame: $0.frame, limits: $1) },
                isLoose: near?.cohort == nil, holdsWindow: near?.cohort?.contains { $0.window == window } ?? false,
                isCertain: near?.isComplete != false && limits != nil)
            update(context)
        }
    }

    /// Where the neighbours end up if the window is snapped to `goal`. Works from `context` alone, so it can follow the
    /// pointer. Empty when that isn't certain: a tiled group, Space or display has changed since it was read, or the
    /// Ring has changed the display's columns (`changed`), which the snap applies first.
    func previewedNeighbours(for goal: CGRect, in context: SnapPreviewContext, displays: [DisplayContext],
                             changed: Set<String>) -> [CGRect] {
        let goals = context.surroundings.neighbourGoals(for: goal, displays: displays)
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
