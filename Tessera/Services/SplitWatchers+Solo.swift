import AppKit
import TesseraCore

/// A receipt for the menu. The window, Space, frame and Undo step must all still agree.
struct SoloMove {
    let window: WindowRef
    let frame: CGRect
    let marker: Int
    let display: String
    let ticket: WindowMutationContext.Ticket
}

extension SplitWatchers {
    func stopSolo(on key: String) {
        soloObservers.removeValue(forKey: key)?.stop()
    }

    func stopSoloObservers() {
        for watcher in soloObservers.values { watcher.stop() }
        soloObservers.removeAll()
    }

    /// Reuse the AX subscriptions and drag debounce, without registering a one-member tiled group.
    func observeSolo(_ group: ManagedWindowGroup, on display: DisplayContext, ticket: WindowMutationContext.Ticket) {
        let key = display.id.storageKey
        let origin = workspaceKey(key, ticket: ticket)
        let settings = model.settings
        guard ownMoves == 0, settings.learnSplits, group.count == 1, let entry = group.first,
              let app = entry.window.bundleID, SoloLayout.isValidKey(app), !settings.tilingExcludedBundleIDs.contains(app),
              let layout = settings.soloLayout(on: display), layout.learn || layout.restoreOnOpen,
              workspaceStore[origin]?.reserved.isEmpty != false, workspaceStore[origin]?.focusPaused != true,
              windows.mutationContext.isCurrent(ticket, on: [key], refreshSpaces: true) else {
            stopSolo(on: key)
            return
        }
        let learns = !noLearn.contains(SplitKey(group, on: display))
        if let active = soloObservers[key], active.watches(group) {
            if active.learns != learns {
                WindowMutationScope.$ticket.withValue(ticket) { active.updateBaseline(group, learns: learns) }
            } else {
                active.renewIfStale(ticket)
            }
            return
        }
        stopSolo(on: key)
        let watcher = SplitWatcher(windows: windows, displays: displays, model: model, mouseButtonsPressed: mouseDown)
        watcher.soloOnly = true
        watcher.onLearned = { [weak self] message in self?.onLearned?(message) }
        watcher.onEnded = { [weak self] in self?.armSoon() }
        watcher.onHandBegan = { [weak self, weak watcher] in
            guard let self, let watcher, let previous = watcher.watchContext,
                  let next = self.windows.mutationContext.overridingLayouts(previous, on: [key]) else { return }
            watcher.acceptHandContext(next)
            if self.lastSoloMove?.display == key { self.lastSoloMove = nil }
        }
        soloObservers[key] = watcher
        watcher.watch(group, display: display, learns: learns)
    }

    /// Only launch/startup paths call this. Re-arming a watcher or focusing an app must never move it.
    @discardableResult
    func restoreSolo(_ candidate: WindowRef, on display: DisplayContext,
                     ticket: WindowMutationContext.Ticket) async -> Bool {
        let settings = model.settings
        let key = display.id.storageKey
        let origin = workspaceKey(key, ticket: ticket)
        guard !model.isTilingPaused, settings.learnSplits, settings.splitTilesNewWindow,
              let policy = settings.soloLayout(on: display), policy.restoreOnOpen,
              !settings.tilingExcludedBundleIDs.contains(candidate.bundleID ?? ""),
              !model.isReplacingSettings, ownMoves == 0 else { return false }
        let read = await windows.visibleWindowsCounted(on: display.frame, primaryHeight: ticket.topology.primaryHeight,
                                                       excluding: settings.tilingExcludedBundleIDs, includeCovered: true)
        guard !Task.isCancelled, ownMoves == 0, !model.isReplacingSettings, read.skipped == 0,
              read.found.count == 1, let entry = read.found.first, entry.window == candidate,
              displays.displays.contains(display), ticket.topology.contains(display),
              windows.mutationContext.isCurrent(ticket, on: [key], refreshSpaces: true),
              layoutSettingsMatch(settings, on: key), pendingFills[key] == nil, pendingResumes[key] == nil,
              workspaceStore[origin]?.reserved.isEmpty != false, workspaceStore[origin]?.focusPaused != true,
              workspaceStore[origin]?.recoveryPending != true,
              soloObservers[key]?.adjusting != true, !mouseDown(), !model.isTilingPaused else { return false }
        let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
        let effective = settings.effectiveSoloLayout(on: display)
        guard let goal = effective.target(for: candidate.bundleID, current: entry.frame, usable: usable),
              !CommandExecutor.sameFrame(goal, entry.frame) else {
            observeSolo(read.found, on: display, ticket: ticket)
            return true
        }
        beginOwnMove()
        defer { endOwnMove() }
        let result = await WindowMutationScope.$ticket.withValue(ticket) {
            await WindowMutationScope.$handPause.withValue(HandPause(mouseDown: mouseDown)) {
                await windows.moveTogether([(window: candidate, goal: goal)], primaryHeight: ticket.topology.primaryHeight,
                                           duration: model.glideSeconds, expectedFrames: [entry.frame])
            }
        }
        guard !Task.isCancelled, let frame = result.landed.first ?? nil,
              windows.mutationContext.isCurrent(ticket, on: [key], refreshSpaces: true) else { return false }
        noteAutoMoved([(candidate, frame)])
        if let marker = result.undoMarker {
            lastSoloMove = SoloMove(window: candidate, frame: frame, marker: marker, display: key, ticket: ticket)
        }
        return true
    }
}

extension SplitWatcher {
    /// A second, complete read prevents a covered peer, changed Space or replaced window from
    /// turning a group resize into a permanent app preference.
    func learnSolo(_ revision: Int, key: SplitKey) async {
        defer {
            if revision == generation, !Task.isCancelled {
                handWindow = nil
                adjusting = false
            }
        }
        guard learns, let handWindow, let app = handWindow.bundleID, SoloLayout.isValidKey(app),
              let ticket = watchContext, let before = baseline.first, before.window == handWindow,
              let display = displays.displays.first(where: { $0.id.storageKey == key.display }),
              ticket.topology.contains(display), !model.isReplacingSettings else { return }
        let layout = model.settings.effectiveSoloLayout(on: display)
        guard layout.learn, !layout.keepApps.contains(app) else { return }
        let read = await windows.visibleWindowsCounted(on: display.frame, primaryHeight: ticket.topology.primaryHeight,
                                                       excluding: model.settings.tilingExcludedBundleIDs, includeCovered: true)
        guard !Task.isCancelled, revision == generation, !mouseButtonsPressed(),
              model.settings.learnSplits, !model.isReplacingSettings, displays.displays.contains(display),
              model.settings.effectiveSoloLayout(on: display) == layout, !model.settings.tilingExcludedBundleIDs.contains(app),
              windows.mutationContext.isCurrent(ticket, on: [key.display], refreshSpaces: true) else { return }
        guard read.skipped == 0, read.found.count == 1, let after = read.found.first, after.window == handWindow else {
            stop()
            onEnded?()
            return
        }
        baseline = read.found
        var updated = layout
        let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
        guard !CommandExecutor.sameFrame(before.frame, after.frame),
              updated.remember(after.frame, for: app, usable: usable) else { return }
        var next = model.settings
        guard next.rememberSolo(after.frame, for: app, on: display) else { return }
        model.settings = next
        onLearned?("Remembered last window · " + HelpEvent.appName(handWindow))
    }
}
