import AppKit
import TesseraCore

/// What the neighbour preview last read, and which tiled groups it read, to notice when one changes.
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

    /// Reads the windows around `window` for as long as the Ring is open. `update` gets nil as soon as a window opens,
    /// closes, moves or changes order, or a tiled group changes, and what is there now once that has stopped. Noticing
    /// asks the window server alone, off the main thread; apps are asked again only after a change.
    func followSnapSurroundings(of window: WindowRef, current: CGRect, displays: [DisplayContext],
                                ticket: WindowMutationContext.Ticket, update: (SnapPreviewContext?) -> Void) async {
        guard snapMovesNeighbours(of: window) else { return }
        func cohorts() -> [[WindowRef]?] {
            displays.map { splitWatcher.activeManagedCohort(on: $0.id.storageKey, ticket: ticket)?.map(\.window) }
        }
        var seen = (await windows.windowsInSight(), cohorts()), settled = true
        await readSnapSurroundings(of: window, current: current, displays: displays, ticket: ticket, update: update)
        // With neither, no snap moves a neighbour.
        while model.settings.splitSnapRebalanceScope == .everyDisplay || cohorts().contains(where: { $0 != nil }) {
            do { try await Task.sleep(for: Self.surroundingsInterval) } catch { return }
            let now = (await windows.windowsInSight(), cohorts())
            guard !Task.isCancelled else { return }
            if now != seen {
                seen = now
                if settled { update(nil) }
                settled = false
            } else if !settled {
                settled = true
                await readSnapSurroundings(of: window, current: current, displays: displays, ticket: ticket, update: update)
            }
        }
    }

    /// How long an outline can outlast a change, besides the look itself.
    static let surroundingsInterval = Duration.milliseconds(200)

    /// Reads the windows around `window` once, for `previewedNeighbours`. `update` gets the result after each of
    /// `displays`, so the first one can be shown while another is still being read. No read runs on the main thread.
    func readSnapSurroundings(of window: WindowRef, current: CGRect, displays: [DisplayContext],
                              ticket: WindowMutationContext.Ticket, update: (SnapPreviewContext) -> Void) async {
        // The snap goes by where the window was when the Ring opened, and leaves the neighbours alone if it has moved since.
        guard snapMovesNeighbours(of: window),
              let now = await windows.previewFrame(of: window, primaryHeight: ticket.topology.primaryHeight),
              WindowService.matches(now, current),
              let limits = await windows.restingLimits(of: [(window, now)])?.first else { return }
        var context = SnapPreviewContext(window: window, ticket: ticket,
                                         surroundings: SnapSurroundings(current: current, limits: limits))
        for display in displays where ticket.topology.contains(display) {
            let near = await snapNeighbours(of: window, on: display, ticket: ticket, forPreview: true)
            let found = near?.windows ?? []
            let limits = await windows.restingLimits(of: found)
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
