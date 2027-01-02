import AppKit
import TesseraCore

extension SplitWatchers {
    /// Runs deferred post-launch monitoring (lifecycle observer registration and initial on-screen presence)
    /// after `CGEventTap` has started so cold launch never stalls on WindowServer or AX IPC.
    func startPostLaunchMonitoring() {
        ensureLifecycleTimer()
        guard model.settings.learnSplits else { return }
        if Permissions.isAccessibilityTrusted { lifecycle.refresh() }
        recordOnScreenPresence()
    }

    func scheduleRestoration() {
        startupRestore?.cancel()
        let ticket = windows.mutationContext.capture()
        startupRestore = Task { [weak self] in
            await WindowMutationScope.$ticket.withValue(ticket) { await self?.restoreKnownGroups() }
            if !Task.isCancelled { self?.startupRestore = nil }
        }
    }

    func restoreKnownGroups() async {
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        await WindowMutationScope.$ticket.withValue(ticket) { await restoreKnownGroups(ticket) }
    }

    private func restoreKnownGroups(_ ticket: WindowMutationContext.Ticket) async {
        let settings = model.settings
        guard !model.isTilingPaused, settings.learnSplits, settings.splitTilesNewWindow else { return }
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        var remaining = displays.displays[...]
        while let display = remaining.popFirst() {
            let key = display.id.storageKey
            guard await mouseReleased(on: [key], ticket: ticket) else {
                if Task.isCancelled { return } else { continue }
            }
            guard Permissions.isAccessibilityTrusted else { return }
            guard !model.isReplacingSettings, layoutSettingsMatch(settings, on: key) else { continue }
            guard ticket.topology.contains(display), windows.mutationContext.isCurrent(ticket, on: [display.id.storageKey], refreshSpaces: true) else { continue }
            let exposed = await windows.visibleWindowsCounted(
                on: display.frame, primaryHeight: ticket.topology.primaryHeight,
                excluding: settings.tilingExcludedBundleIDs)
            guard !Task.isCancelled, ownMoves == 0 else { return }
            guard exposed.skipped == 0 else { continue }
            var found = exposed.found
            var saved = settings.learnedFrames(for: found, display: display)
            if saved == nil, !found.isEmpty, settings.learnedSplits.contains(where: { $0.key.display == key }),
               windows.mutationContext.isCurrent(ticket, on: [key], refreshSpaces: true) {
                // A fully stacked group loses members to occlusion. Only adopt the complete cohort if
                // it matches a saved split. Solo eligibility still comes from the exposed scan.
                let all = await windows.visibleWindowsCounted(
                    on: display.frame, primaryHeight: ticket.topology.primaryHeight,
                    excluding: settings.tilingExcludedBundleIDs, includeCovered: true)
                if all.skipped == 0, all.found.count > found.count,
                   let match = settings.learnedFrames(for: all.found, display: display) {
                    found = all.found
                    saved = match
                }
            }
            guard !Task.isCancelled, ownMoves == 0, !model.isTilingPaused else { return }
            guard !mouseDown() else { remaining.insert(display, at: remaining.startIndex); continue }
            guard !model.isReplacingSettings, layoutSettingsMatch(settings, on: key),
                  windows.mutationContext.isCurrent(ticket, on: [key], refreshSpaces: true),
                  displays.displays.contains(display) else { continue }
            guard found.count > 1, let saved else {
                if exposed.found.count == 1, settings.soloLayout(on: display)?.restoreOnOpen == true {
                    await restoreSolo(exposed.found[0].window, on: display, ticket: ticket)
                }
                continue
            }

            // A valid manual arrangement is authoritative; startup only recovers stacked known groups.
            let overlaps = found.indices.contains { a in
                found.indices.contains { b in
                    a < b && found[a].frame.intersection(found[b].frame).width > 2
                        && found[a].frame.intersection(found[b].frame).height > 2
                }
            }
            let before = found.map(\.frame)
            // The minimum tile size limits what Tessera works out itself, never a split the user made.
            let usesSaved = GroupTiling.acceptsLearnedFrames(saved, on: display)
            let goals = usesSaved ? saved : GroupTiling.plan(for: before, display: display)?.frames
            guard overlaps, let goals, zip(before, goals).contains(where: { !CommandExecutor.sameFrame($0.0, $0.1) }) else { continue }
            beginOwnMove()
            let pause = handPause(on: key, ticket: ticket)
            let (landed, _) = await WindowMutationScope.$handPause.withValue(pause) {
                await windows.moveTogether(Array(zip(found.map(\.window), goals)),
                                           primaryHeight: ticket.topology.primaryHeight, duration: model.glideSeconds,
                                           minimumTileSize: usesSaved ? nil : GroupTiling.minimumTileSize(on: display),
                                           undoingIfRefused: before, expectedFrames: before, requiringExactLandings: true)
            }
            endOwnMove()
            let landedGroup: ManagedWindowGroup = zip(found, landed).compactMap { entry, frame in frame.map { (entry.window, $0) } }
            if !landedGroup.isEmpty { noteAutoMoved(landedGroup) }
            if pause.gaveUp { remaining.insert(display, at: remaining.startIndex); continue }
            if usesSaved, landed.allSatisfy({ $0 != nil }) { usedSplit(SplitKey(found, on: display)) }
        }
    }

}
