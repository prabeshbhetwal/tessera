import Foundation
import os
import TesseraCore

/// Settings writes: debounced while the person edits, flushed when the app quits (see `AppDelegate`).
extension Coordinator {
    private static let saveLog = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "coordinator")

    func configureSettingsIO() {
        model.onPointThresholdRaised = { [weak self] points in
            self?.showHUD("Point threshold raised to \(Int(points)) pt to fit the Ring.", always: true)
        }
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
            try await store.importSettings(from: url, securityScoped: scoped)
        }
        model.applyReviewedImport = { [weak self] reviewed in
            guard let self else { throw SettingsError.invalid("Settings are unavailable.") }
            return try await replaceSettings(with: reviewed)
        }
        model.importSettings = { [weak self, store] url, scoped in
            guard let self else { throw SettingsError.invalid("Settings are unavailable.") }
            let reviewed = try await store.importSettings(from: url, securityScoped: scoped)
            return try await replaceSettings(with: reviewed)
        }
    }

    private func replaceSettings(with imported: SettingsStore.ReviewedImport) async throws -> [String] {
        guard importTask == nil else { throw SettingsError.invalid("A settings import is already in progress.") }
        lastImportFailed = false
        let task = Task {
            model.isReplacingSettings = true
            defer { model.isReplacingSettings = false }
            // A drag the import interrupts ends here, so its pending value is saved or replaced like any other edit.
            model.isAdjusting = false
            cancelSessionBeforeImport()
            cancelDebouncedSave()
            _ = await saveTask?.value
            // Login Items status is XPC: read it off main, at the same point in the sequence as before.
            let loginStatus = await Task.detached(priority: .userInitiated) { SettingsModel.readLoginItemStatus() }.value
            let launchAtLogin = SettingsModel.currentLoginItemPreference(fallback: model.settings.launchAtLogin,
                                                                        status: loginStatus)
            let settings: TesseraSettings
            do {
                settings = try await store.replace(with: imported, launchAtLogin: launchAtLogin, previous: model.settings)
            } catch {
                lastImportFailed = true
                if let unsavedSettings { scheduleSave(unsavedSettings, preservingImportFailure: true) }
                throw error
            }
            unsavedSettings = nil
            model.applyImportedSettings(settings)
            model.saveError = nil
            saveFailing = false
            return imported.repairs
        }
        importTask = task
        let result = await task.result
        if importTask == task { importTask = nil }
        if case .success = result, !hasPendingSettingsWork { onSettingsSaved?() }
        return try result.get()
    }

    var hasPendingSettingsWork: Bool { unsavedSettings != nil || importTask != nil }

    /// Writes `settings` once edits pause for 300 ms; a newer change replaces it.
    func scheduleSave(_ settings: TesseraSettings, preservingImportFailure: Bool = false) {
        if !preservingImportFailure { lastImportFailed = false }
        unsavedSettings = settings
        // A drag in progress is saved once, when it ends (quitting still flushes it).
        if model.isAdjusting {
            cancelDebouncedSave()
        } else {
            enqueueSave(after: .milliseconds(300))
        }
    }

    func resumeSaveAfterQuit() {
        lastImportFailed = false
        guard unsavedSettings != nil, model.retrySave != nil, importTask == nil else { return }
        enqueueSave(after: .zero)
    }

    private func cancelDebouncedSave() {
        if saveTask != quitSaveTask { saveTask?.cancel() }
    }

    // Debounce and quit use the same queue, including a cancelled write that hasn't left file coordination yet.
    @discardableResult
    private func enqueueSave(after delay: Duration) -> Task<Bool, Never> {
        let previous = saveTask
        cancelDebouncedSave()
        let next = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            _ = await previous?.value
            guard !Task.isCancelled, let self else { return false }
            return await writeUnsaved()
        }
        saveTask = next
        return next
    }

    /// Writes any change still waiting on the debounce, after a write already under way finishes.
    func flushSave() async -> SettingsQuitSave.Outcome {
        var importFailed = lastImportFailed
        if let pending = importTask {
            if case .failure = await pending.result { importFailed = true }
            if importTask == pending { importTask = nil }
        }
        while !Task.isCancelled, unsavedSettings != nil {
            let write = enqueueSave(after: .zero)
            quitSaveTask = write
            let saved = await withTaskCancellationHandler { await write.value } onCancel: { write.cancel() }
            if quitSaveTask == write { quitSaveTask = nil }
            guard saved else { return .failed }
        }
        if Task.isCancelled { return .timedOut }
        return importFailed ? .importFailed : .saved
    }

    private func writeUnsaved() async -> Bool {
        guard let settings = unsavedSettings else { return true }
        do {
            try await store.save(settings)
            if unsavedSettings == settings { unsavedSettings = nil }
            saveFailing = false
            model.saveError = nil
            if !hasPendingSettingsWork { onSettingsSaved?() }
            return true
        } catch is CancellationError {
            return false
        } catch let conflict as SettingsStore.ExternalChange {
            model.saveError = conflict.recovery == nil
                ? "Tessera kept the settings file on disk. You can export your edits before quitting."
                : conflict.localizedDescription
            if !saveFailing { showHUD(SettingsStore.ExternalChange.title, always: true) }
            saveFailing = true
        } catch let refusal as SettingsStore.SaveRefusal {
            // The launch alert already said changes aren't saved this run (the file on disk is being kept);
            // a HUD per edit would only repeat it. Logged once.
            model.saveError = "Tessera is preserving the existing settings file. Changes cannot be saved in this session."
            model.retrySave = nil
            if !saveFailing { Self.saveLog.notice("settings not saved this run: \(String(describing: refusal), privacy: .public)") }
            saveFailing = true
        } catch {
            model.saveError = (error as? SettingsError)?.localizedDescription ?? "Your changes could not be saved. Try again."
            Self.saveLog.error("settings save failed: \(error.localizedDescription, privacy: .public)")
            Diagnostics.report(.settingsSaveFailed, error)
            // Once per run of failures, even with messages turned off: the change would be lost silently otherwise.
            if !saveFailing { showHUD("Couldn’t save settings", always: true) }
            saveFailing = true
        }
        return false
    }
}
