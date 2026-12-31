import AppKit
import TesseraCore

extension SplitWatchers {
    /// The split for `key` was just used, so it is the last to be dropped to make room for another.
    func usedSplit(_ key: SplitKey) { usedSplits([key]) }

    /// Splits that gave their sizes together keep the order they were in.
    func usedSplits(_ keys: Set<SplitKey>) {
        guard !keys.isEmpty else { return }
        let splits = model.settings.learnedSplits
        model.learn(splits.map(\.key).filter(keys.contains).reduce(splits) { SplitMemory.touch($1, in: $0) })
    }

    func layoutSettingsMatch(_ settings: TesseraSettings, on display: String) -> Bool {
        WindowLayoutPolicy.matches(settings, model.settings, display: display)
    }

    func configurationChanged(_ settings: TesseraSettings) {
        let previous = lastLayoutSettings
        let affected = Set(displays.displays.map { $0.id.storageKey }.filter {
            !WindowLayoutPolicy.matches(previous, settings, display: $0)
                || (!model.isLearningSplits && !WindowLayoutPolicy.sameSplits(previous, settings, display: $0))
        })
        if !model.isLearningSplits {
            for key in noLearn.union(learningChoices.keys) where key.apps.count == 1 {
                let app = key.apps[0]
                let oldSolo = previous.effectiveSoloLayout(forDisplayKey: key.display)
                let newSolo = settings.effectiveSoloLayout(forDisplayKey: key.display)
                if oldSolo.apps[app] != newSolo.apps[app]
                    || oldSolo.keepApps.contains(app) != newSolo.keepApps.contains(app)
                    || (!oldSolo.learn && newSolo.learn) {
                    setLearning(true, for: key)
                }
            }
        }
        if model.isLearningSplits {
            for key in watchers.keys where fillGroups[key]?.isEmpty != false
                && !WindowLayoutPolicy.sameSplits(previous, settings, display: key) { snapshotSettledGroup(on: key) }
        }
        lastLayoutSettings = settings
        guard !affected.isEmpty else { return }
        snapshotActiveWorkspaces()
        windows.mutationContext.invalidateLayouts(on: affected)
        cancelLayouts(affected)
        displays.refreshForSettingsChange()
        if !settings.learnSplits { stop(); return }
        if !settings.splitFillsClosedGap {
            for key in currentWorkspaceKeys() where affected.contains(key.display) {
                workspaceStore[key]?.recoveryPending = false
            }
        }
        for key in affected {
            watchers[key]?.renewContext(windows.mutationContext.capture())
            let origin = workspaceKey(key)
            if workspaceStore[origin]?.recoveryPending == true, settings.splitFillsClosedGap { resumeWorkspace(origin) }
        }
        armSoon()
    }

    func cancelLayouts(_ displays: Set<String>) {
        for key in displays {
            stopSolo(on: key)
            pendingFills[key]?.cancel(); pendingFills[key] = nil; fillIDs[key] = nil; fillGroups[key] = nil
            pendingResumes[key]?.cancel(); pendingResumes[key] = nil; resumeIDs[key] = nil
            watchers[key]?.cancelAdjustment()
        }
    }

    func cancelLearning(on display: String) {
        watchers[display]?.cancelAdjustment()
    }

    /// Stop active work as Undo begins. Once the restored frames are known, only those
    /// displays lose their delayed retries. A hidden group still waits for its app to return.
    func undoSupersedesRecovery(on restored: Set<String>? = nil) {
        let affected = restored ?? Set(pendingFills.keys).union(pendingResumes.keys)
        guard !affected.isEmpty else { return }
        let ticket = windows.mutationContext.capture()
        let interrupted = affected.filter { key in
            guard let record = workspaceStore[workspaceKey(key, ticket: ticket)] else { return false }
            return record.obstructedClose != nil || (record.recoveryPending && !record.group.isEmpty)
        }
        guard !interrupted.isEmpty else { return }
        explicitLayout(on: interrupted, ticket: ticket)
    }

    /// A Coach restore changes the learned layout synchronously. Carry its new layout epoch into
    /// the tile while retaining the Space and screen topology on which the card was checked.
    func beginExplicitTile(on display: String, using original: WindowMutationContext.Ticket,
                           restoring event: HelpEvent?) -> WindowMutationContext.Ticket? {
        let context = windows.mutationContext
        let previous = model.settings.learnedSplits
        let restored = event?.restoringPreviousSplit(in: previous)
        if event != nil && (restored == nil || model.isReplacingSettings) { return nil }
        guard var ticket = context.overridingLayouts(original, on: [display]) else { return nil }
        if let restored, restored != previous {
            model.settings.learnedSplits = restored
            guard let updated = context.acceptingLayoutChange(ticket, on: [display]) else {
                model.settings.learnedSplits = previous
                return nil
            }
            ticket = updated
        }
        explicitLayout(on: [display], ticket: ticket)
        return ticket
    }

    func explicitLayout(on displays: Set<String>, ticket: WindowMutationContext.Ticket) {
        cancelLayouts(displays)
        for key in displays {
            let origin = workspaceKey(key, ticket: ticket)
            workspaceStore[origin]?.obstructedClose = nil
            workspaceStore[origin]?.recoveryPending = false
            watchers[key]?.renewContext(ticket)
        }
    }

    func handAdjusted(_ display: String) {
        let original = windows.mutationContext.capture()
        guard activeWorkspaceKeys[display] == workspaceKey(display, ticket: original),
              let ticket = windows.mutationContext.overridingLayouts(original, on: [display]) else { return }
        pendingFills[display]?.cancel(); pendingFills[display] = nil; fillIDs[display] = nil; fillGroups[display] = nil
        pendingResumes[display]?.cancel(); pendingResumes[display] = nil; resumeIDs[display] = nil
        let key = workspaceKey(display, ticket: ticket)
        workspaceStore[key]?.obstructedClose = nil
        workspaceStore[key]?.recoveryPending = false
        watchers[display]?.acceptHandContext(ticket)
    }
}
