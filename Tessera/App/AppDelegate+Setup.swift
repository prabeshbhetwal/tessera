import AppKit
import os
import TesseraCore

/// What a first launch starts with, and setup's first snap.
extension AppDelegate {
    /// Traces an earlier Tessera leaves in its preferences even when the person never changed a setting (settings are
    /// only written on a change). Read before this launch adds its own.
    static func hasRunBefore(_ preferences: [String: Any]) -> Bool {
        preferences.keys.contains { key in
            key == "onboardingStep" || key == urlAutomationEnabledKey
                || ["SU", "NSStatusItem", "NSWindow Frame Tessera"].contains(where: key.hasPrefix)
        }
    }

    static func ownPreferences() -> [String: Any] {
        Bundle.main.bundleIdentifier.flatMap(UserDefaults.standard.persistentDomain(forName:)) ?? [:]
    }

    /// What to start with. On a Mac new to Tessera, nothing rearranges by itself until enabled in Settings; that is saved
    /// at once, so closing setup early or a relaunch keeps it. Anyone else gets exactly what was loaded. Whether this Mac
    /// is new is settled before the save, so one that fails leaves the next launch to try again, still unanswered.
    static func startingSettings(_ loaded: SettingsStore.LoadResult, ranBefore: Bool, store: SettingsStore,
                                 progress: SetupProgress = SetupProgress()) async -> TesseraSettings {
        let isNew = progress.isNewInstall(foundNoFile: loaded.foundNoFile, ranBefore: ranBefore)
        guard isNew, loaded.isFallback else { return loaded.settings }
        do { try await store.save(.newInstall) } catch {
            // Still waits this time; the next settings change or launch saves it.
            Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "app")
                .error("Could not save first settings: \(error.localizedDescription, privacy: .public)")
        }
        return .newInstall
    }

    func wireSetup(_ coordinator: Coordinator) {
        let snap = coordinator.presenter.setupSnap
        coordinator.executor.onSnap = { [weak snap] in
            snap?.record($1, of: WindowService.key(for: $0), receipt: $2, began: $3)
        }
        coordinator.executor.onInteractiveUndo = { [weak snap] result, began in
            guard let snap, snap.listeningSince != nil, let marker = result.undoneMarker else { return }
            snap.recordUndo(marker: marker, restored: result.reversed.map { AnyHashable($0.move.key) }, began: began)
        }
        snap.undo = { event in
            let result = await CommandBridge.execute(.undo, source: .coach, coachRequest: .init(event: event, action: .undoMove))
            if result.ok, result.message == nil { return nil }
            return result.ok ? result.message : "That move can’t be undone any more. Something else may have moved since."
        }
        model.setTilingPaused = { [weak watcher = coordinator.executor.splitWatcher] in watcher?.setPaused($0) }
    }

    func menuSource() -> MenuBarMenu.Source {
        MenuBarMenu.Source(
            presenter: { [weak self] in self?.coordinator?.presenter },
            run: { [weak self] command in
                guard let coordinator = self?.coordinator else { return }
                Task { await coordinator.run(command, source: .menu) }
            },
            front: { [weak self] in await self?.coordinator?.executor.menuFrontContext() },
            autoTileAction: { [weak self] in await self?.coordinator?.executor.activeAutoTileAction() },
            solo: { [weak self] front in await self?.coordinator?.executor.soloMenu(front: front) },
            canUndo: { [weak self] in
                guard let self, let coordinator = self.coordinator else { return false }
                return await coordinator.executor.windows.hasUndoSteps(excluding: Set(model.settings.excludedBundleIDs))
            },
            canRedo: { [weak self] in await self?.coordinator?.executor.canRedo() ?? false },
            tiled: { [weak self] in self?.coordinator?.executor.tiledStatus() },
            displays: { [weak self] in self?.coordinator?.displays.displays ?? [] },
            stopTiling: { [weak self] in self?.coordinator?.executor.splitWatcher.excludeFromAutoTiling($0) }
        )
    }
}

extension CommandExecutor {
    /// The menu's status line: the display in use and the size of the group watched there.
    func tiledStatus() -> (display: String, windows: Int?)? {
        guard let display = displays.displays.inUse else { return nil }
        return (HelpEvent.displayName(display),
                model.settings.learnSplits ? splitWatcher.watchers[display.id.storageKey]?.watched.count ?? 0 : nil)
    }
}
