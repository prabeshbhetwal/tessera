import AppKit
import Carbon
import TesseraCore

/// Only the settings I/O extension runs. There is no event tap, window service or real settings path.
@MainActor final class Coordinator {
    let model = SettingsModel()
    let store: SettingsStore
    var importTask: Task<[String], Error>?
    var saveTask: Task<Bool, Never>?
    var quitSaveTask: Task<Bool, Never>?
    var unsavedSettings: TesseraSettings?
    var onSettingsSaved: (() -> Void)?
    var saveFailing = false
    var notices: [String] = []

    init(_ store: SettingsStore) { self.store = store }
    func cancelSessionBeforeImport() {}
    func showHUD(_ message: String, always: Bool) { notices.append(message) }
}

@MainActor
func verifySettingsPersistence() throws {
    try runAsync {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let live = folder.appendingPathComponent("settings.json")
        let source = folder.appendingPathComponent("import.json")
        let store = SettingsStore(fileURL: live)
        let coordinator = Coordinator(store)
        coordinator.configureSettingsIO()
        _ = await store.load()

        var settings = TesseraSettings.defaults
        settings.defaultGap = 12
        var original = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any] ?? [:]
        original["futurePreference"] = "from review"
        try JSONSerialization.data(withJSONObject: original).write(to: source)
        guard let inspect = coordinator.model.inspectImport, let apply = coordinator.model.applyReviewedImport else {
            throw FixtureFailure(detail: "Settings import is unavailable")
        }
        let reviewed = try await inspect(source, false)
        settings.defaultGap = 20
        try JSONEncoder().encode(settings).write(to: source, options: .atomic)
        _ = try await apply(reviewed)
        let imported = await store.load().settings
        try require(imported.defaultGap == 12, "A changed file replaced the reviewed settings")
        let result = try JSONSerialization.jsonObject(with: Data(contentsOf: live)) as? [String: Any]
        try require(result?["futurePreference"] as? String == "from review", "Import dropped an unknown key from the review")

        coordinator.model.settings.ring.pointing = false
        coordinator.model.settings.ring.radius = 100
        let entry = SettingsCatalog.entries.first { $0.id == "ring/Pointing: a longer move picks a column of the grid" }
        guard let entry, let toggle = SearchQuickToggles.switch(for: entry) else {
            throw FixtureFailure(detail: "Pointing quick toggle is absent")
        }
        toggle.set(true, on: coordinator.model)
        let ring = coordinator.model.settings.ring
        try require(ring.pointing && ring.radius == 100 && ring.thickness == 22 && ring.flickDistance == 111,
                    "The search toggle didn't preserve the Ring geometry and make Pointing saveable")
        try require(coordinator.notices.last == "Point threshold raised to 111 pt to fit the Ring.", "The threshold change was silent")
        try SettingsValidation.validate(coordinator.model.settings)
        coordinator.scheduleSave(coordinator.model.settings)
        let saved = await SettingsQuitSave.run { await coordinator.flushSave() }
        try require(saved == .saved, "Quit didn't flush the debounced save")
        try require(try SettingsStore.decode(Data(contentsOf: live)).settings.ring == ring, "Quit lost the pending edit")

        let newer = Data(#"{"schemaVersion":999}"#.utf8)
        try newer.write(to: live, options: .atomic)
        _ = await store.load()
        coordinator.scheduleSave(.defaults)
        let failed = await SettingsQuitSave.run { await coordinator.flushSave() }
        try require(failed == .failed && coordinator.unsavedSettings == .defaults, "Failed quit flush discarded pending edits")
        try require(try Data(contentsOf: live) == newer, "Failed quit flush overwrote protected settings")

        var resumeStalledSave: CheckedContinuation<SettingsQuitSave.Outcome, Never>?
        let timedOut = await SettingsQuitSave.run(timeout: .milliseconds(50)) {
            await withCheckedContinuation { resumeStalledSave = $0 }
        }
        resumeStalledSave?.resume(returning: .saved)
        try require(timedOut == .timedOut && resumeStalledSave != nil, "Quit waited for a stalled save")

        for reason in [kAEReallyLogOut, kAERestart, kAEShutDown, kAEQuitAll] {
            let event = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: kAEQuitApplication,
                                               targetDescriptor: nil, returnID: -1, transactionID: 0)
            event.setAttribute(NSAppleEventDescriptor(enumCode: reason), forKeyword: kAEQuitReason)
            try require(!SettingsQuitSave.canAskToQuit(event: event, relaunchingForUpdate: false), "System quit would prompt")
        }
        try require(!SettingsQuitSave.canAskToQuit(event: nil, relaunchingForUpdate: true), "Sparkle relaunch would prompt")
        try require(SettingsQuitSave.canAskToQuit(event: nil, relaunchingForUpdate: false), "Manual quit could not prompt")
    }
    print("PASS reviewed import, Pointing, quit flush, failed and stalled saves, system quit and relaunch policy")
}
