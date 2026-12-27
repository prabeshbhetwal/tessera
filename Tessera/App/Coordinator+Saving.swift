import Foundation
import os
import TesseraCore

/// Settings writes: debounced while the person edits, flushed when the app quits (see `AppDelegate`).
extension Coordinator {
    private static let saveLog = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "coordinator")

    func configureSettingsIO() {
        model.retrySave = { [weak self] in
            guard let self else { return }
            scheduleSave(model.settings)
        }
        model.onAdjustmentEnded = { [weak self] in
            guard let self, let pending = unsavedSettings else { return }
            scheduleSave(pending)
        }
        model.exportSettings = { [weak model, store] url in
            guard let model else { throw SettingsError.invalid("Settings are unavailable.") }
            try await store.export(model.settings, to: url, securityScoped: true)
        }
        model.inspectImport = { [store] url, scoped in
            try await store.importSettings(from: url, securityScoped: scoped).repairs
        }
        model.importSettings = { [weak self] url, scoped in
            guard let self else { throw SettingsError.invalid("Settings are unavailable.") }
            return try await importFromFile(url, securityScoped: scoped)
        }
    }

    private func importFromFile(_ url: URL, securityScoped: Bool) async throws -> [String] {
        guard importTask == nil else { throw SettingsError.invalid("A settings import is already in progress.") }
        let task = Task {
            let imported = try await store.importSettings(from: url, securityScoped: securityScoped)
            var settings = imported.settings
            model.isReplacingSettings = true
            defer { model.isReplacingSettings = false }
            // A drag the import interrupts ends here, so its pending value is saved or replaced like any other edit.
            model.isAdjusting = false
            cancelSessionBeforeImport()
            saveTask?.cancel()
            await saveTask?.value
            // Login Items status is XPC: read it off main, at the same point in the sequence as before.
            let loginStatus = await Task.detached(priority: .userInitiated) { SettingsModel.readLoginItemStatus() }.value
            settings.launchAtLogin = SettingsModel.currentLoginItemPreference(fallback: model.settings.launchAtLogin,
                                                                              status: loginStatus)
            do {
                try await store.replace(with: settings, previous: model.settings)
            } catch {
                if let unsavedSettings { scheduleSave(unsavedSettings) }
                throw error
            }
            unsavedSettings = nil
            model.applyImportedSettings(settings)
            model.saveError = nil
            saveFailing = false
            return imported.repairs
        }
        importTask = task
        defer { importTask = nil }
        return try await task.value
    }

    /// Writes `settings` once edits pause for 300 ms; a newer change replaces it.
    func scheduleSave(_ settings: TesseraSettings) {
        saveTask?.cancel()
        unsavedSettings = settings
        // A drag in progress is saved once, when it ends (quitting still flushes it).
        guard !model.isAdjusting else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await self?.writeUnsaved()
        }
    }

    /// Writes any change still waiting on the debounce, after a write already under way finishes.
    func flushSave() async {
        _ = await importTask?.result
        let pending = saveTask
        pending?.cancel()
        await pending?.value
        await writeUnsaved()
    }

    private func writeUnsaved() async {
        guard let settings = unsavedSettings else { return }
        unsavedSettings = nil
        do {
            try await store.save(settings)
            saveFailing = false
            model.saveError = nil
        } catch is CancellationError {
            // Debounce replacement, import and quit all cancel pending saves. Keep the current edit for retry.
            if unsavedSettings == nil, settings == model.settings { unsavedSettings = settings }
        } catch let refusal as SettingsStore.SaveRefusal {
            // The launch alert already said changes aren't saved this run (the file on disk is being kept);
            // a HUD per edit would only repeat it. Logged once.
            model.saveError = "Tessera is preserving the existing settings file. Changes cannot be saved in this session."
            model.retrySave = nil
            if !saveFailing { Self.saveLog.notice("settings not saved this run: \(String(describing: refusal), privacy: .public)") }
            saveFailing = true
        } catch {
            if unsavedSettings == nil { unsavedSettings = model.settings }
            model.saveError = "Your changes could not be saved. Try again."
            Self.saveLog.error("settings save failed: \(error.localizedDescription, privacy: .public)")
            // Once per run of failures, even with messages turned off: the change would be lost silently otherwise.
            if !saveFailing { showHUD("Couldn’t save settings", always: true) }
            saveFailing = true
        }
    }
}
