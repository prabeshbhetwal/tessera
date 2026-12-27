import AppKit
import ServiceManagement
import TesseraCore

/// A read that finishes after something it depends on changed is dropped.
@MainActor
func verifyLateAnswers() async throws {
    // Login Items: an edit while the status is read wins; without one, the status applies.
    let model = SettingsModel()
    model.settings.launchAtLogin = true
    let login = Gate<SMAppService.Status>()
    let stale = Task { @MainActor in await model.refreshLoginStatus { await login.wait() } }
    await login.reached()
    model.invalidateLoginStatus()
    login.open(.notRegistered)
    let staleStatus = await stale.value
    try require(staleStatus == nil && model.settings.launchAtLogin, "A stale Login Items read reversed an edit")
    let fresh = await model.refreshLoginStatus { .notRegistered }
    try require(fresh == .notRegistered && !model.settings.launchAtLogin, "A current Login Items read was ignored")
    let held = Gate<SMAppService.Status>()
    let cancelled = Task { @MainActor in await model.refreshLoginStatus { await held.wait() } }
    await held.reached()
    cancelled.cancel()
    held.open(.enabled)
    let cancelledStatus = await cancelled.value
    try require(cancelledStatus == nil && !model.settings.launchAtLogin, "A cancelled Login Items read applied")

    // Startup's read began first; a newer read (General opening) answers first and wins.
    let startupModel = SettingsModel()
    let startupGate = Gate<SMAppService.Status>(), newerGate = Gate<SMAppService.Status>()
    let startup = Task { @MainActor in
        await startupModel.refreshLoginStatus(expectedInitial: false) { await startupGate.wait() }
    }
    await startupGate.reached()
    let newer = Task { @MainActor in await startupModel.refreshLoginStatus { await newerGate.wait() } }
    await newerGate.reached()
    newerGate.open(.enabled)
    let newerStatus = await newer.value
    startupGate.open(.notRegistered)
    let startupStatus = await startup.value
    try require(newerStatus == .enabled && startupStatus == nil && startupModel.settings.launchAtLogin,
                "Startup's older Login Items read replaced a newer one")

    // An import keeping the same Boolean still drops a read begun before it.
    let replaced = SettingsModel()
    replaced.settings.launchAtLogin = true
    let preImport = Gate<SMAppService.Status>()
    let early = Task { @MainActor in await replaced.refreshLoginStatus { await preImport.wait() } }
    await preImport.reached()
    var imported = replaced.settings
    imported.settingsWindowOnTop = !imported.keepsSettingsOnTop
    replaced.isReplacingSettings = true
    replaced.applyImportedSettings(imported)
    replaced.isReplacingSettings = false
    preImport.open(.notRegistered)
    let earlyStatus = await early.value
    try require(earlyStatus == nil && replaced.settings.launchAtLogin, "A read from before an import outlived it")

    // CLI link: unknown while changing, and a read from before an install can't hide Uninstall.
    let cli = CLIStatusModel()
    let before = Gate<CLIStatusModel.Status>()
    cli.read = { await before.wait() }
    let old = Task { @MainActor in await cli.refresh() }
    await before.reached()
    cli.invalidate()
    try require(cli.status == nil, "CLI status stayed known during a change")
    cli.read = { .init(installed: true, pathConfigured: true) }
    await cli.refresh()
    before.open(.init(installed: false, pathConfigured: true))
    await old.value
    try require(cli.status?.installed == true, "An older CLI read replaced the installed status")

    // Availability: an older read finishing last doesn't win.
    let availability = AssistantAvailability()
    let slow = Gate<Bool>()
    let first = Task { @MainActor in await availability.refresh { await slow.wait() } }
    await slow.reached()
    await availability.refresh { true }
    slow.open(false)
    let superseded = await first.value
    try require(availability.isAvailable && !superseded, "An older availability read won or authorised model work")
    // Inverse order with yes already published: an older no answers while the newest is still pending. It returns
    // false and leaves the published yes alone until the newest answers.
    let olderNo = Gate<Bool>(), pendingNewest = Gate<Bool>()
    let olderNoRead = Task { @MainActor in await availability.refresh { await olderNo.wait() } }
    await olderNo.reached()
    let newestRead = Task { @MainActor in await availability.refresh { await pendingNewest.wait() } }
    await pendingNewest.reached()
    olderNo.open(false)
    let olderNoAnswer = await olderNoRead.value
    try require(!olderNoAnswer && availability.isAvailable, "A superseded read authorised model work or cleared the switch")
    pendingNewest.open(false)
    let newestAnswer = await newestRead.value
    try require(!newestAnswer && !availability.isAvailable, "The newest no did not publish")
    // Opposite order: the newer read says no first, so the older yes neither publishes nor answers yes.
    let older = Gate<Bool>(), newerNo = Gate<Bool>()
    let olderRead = Task { @MainActor in await availability.refresh { await older.wait() } }
    await older.reached()
    let newerRead = Task { @MainActor in await availability.refresh { await newerNo.wait() } }
    await newerNo.reached()
    newerNo.open(false)
    let newerAnswer = await newerRead.value
    older.open(true)
    let olderAnswer = await olderRead.value
    try require(!newerAnswer && !olderAnswer && !availability.isAvailable, "A superseded yes reached the warmer")
    // The newest read cancelled by its caller publishes nothing.
    let heldAvailability = Gate<Bool>()
    let cancelledRead = Task { @MainActor in await availability.refresh { await heldAvailability.wait() } }
    await heldAvailability.reached()
    cancelledRead.cancel()
    heldAvailability.open(true)
    let cancelledAnswer = await cancelledRead.value
    try require(!cancelledAnswer && !availability.isAvailable, "A cancelled availability read published")
    // The search switch's own check: callers share one read, which publishes.
    let shown = Gate<Bool>()
    var calls = 0
    availability.read = { calls += 1; return await shown.wait() }
    availability.refreshForDisplay()
    availability.refreshForDisplay()
    await shown.reached()
    shown.open(true)
    for _ in 0..<100 where !availability.isAvailable { await Task.yield() }
    try require(calls == 1 && availability.isAvailable, "The switch's availability check didn't coalesce and publish")

    try await verifyAssistantRuns()
}

/// What the search panel would read now, changed by the checks while an answer is on its way.
@MainActor
private final class PanelState {
    var hotkeys = TesseraSettings.defaults.hotkeys
    var enabled = true
    var direct: [SettingsEntry] = []
    var warmed = 0
    var query = "stop windows touching each other"
    let cache = SearchResultsCache()

    func current() -> (run: AssistantSearch.Run, local: SearchResultsCache.Snapshot) {
        let inputs = SearchResultsCache.Inputs(query: query, hotkeys: hotkeys)
        var local = cache.snapshot(inputs, suggestions: [])
        local.direct += direct
        return (AssistantSearch.Run(inputs: inputs, usesAppleIntelligence: enabled), local)
    }
}

@MainActor
private func verifyAssistantRuns() async throws {
    let panel = PanelState()
    let assistant = AssistantSearch()
    assistant.debounce = .zero
    assistant.checkAvailability = { true }
    assistant.prewarm = { _ in panel.warmed += 1 }
    guard let pick = SettingsCatalog.entries.first(where: { $0.id == "displays/Gap" }) else {
        throw FixtureFailure(detail: "No Gap entry")
    }

    // Each change made while the answer is on its way drops it.
    let changes: [(String, @MainActor () -> Void, @MainActor () -> Void)] = [
        ("a new shortcut", { panel.hotkeys.removeLast() }, { panel.hotkeys = TesseraSettings.defaults.hotkeys }),
        ("a direct match", { panel.direct = [pick] }, { panel.direct = [] }),
        ("the switch", { panel.enabled = false }, { panel.enabled = true }),
        ("closing the panel", { assistant.cancel() }, {}),
    ]
    for (name, change, undo) in changes {
        let answer = Gate<[SettingsEntry]?>()
        assistant.ask = { _, _ in await answer.wait() }
        let run = panel.current().run
        let published = Task { @MainActor in await assistant.run(run) { panel.current() } }
        await answer.reached()
        try require(assistant.thinking == false || panel.current().local.local.isEmpty, "Loading row hid local results")
        change()
        answer.open([pick])
        let shown = await published.value
        try require(!shown && assistant.suggestions(for: run).isEmpty && !assistant.thinking, "A late answer won over \(name)")
        undo()
    }
    try require(panel.warmed == 0, "A dropped answer warmed another session")

    // A timeout or error answers nil: nothing shown, and no session warmed straight away.
    assistant.ask = { _, _ in nil }
    let failed = await assistant.run(panel.current().run) { panel.current() }
    try require(!failed && panel.warmed == 0, "A failed answer warmed a session")
    // A current answer is shown and warms the next search's session once.
    assistant.ask = { _, _ in [pick] }
    let run = panel.current().run
    let shown = await assistant.run(run) { panel.current() }
    try require(shown && assistant.suggestions(for: run) == [pick] && panel.warmed == 1, "A current answer was not shown")

    // A → B → A: B supersedes A's picks, so returning to A, or A failing again, never shows them.
    let first = panel.query
    panel.query = "make every window fill its half"
    assistant.ask = { _, _ in nil }
    _ = await assistant.run(panel.current().run) { panel.current() }
    panel.query = first
    let back = panel.current().run
    try require(assistant.suggestions(for: back).isEmpty, "Picks from an earlier search came back")
    let rerun = await assistant.run(back) { panel.current() }
    try require(!rerun && assistant.suggestions(for: back).isEmpty, "A failed rerun showed earlier picks")
    // Closing the panel drops shown picks too.
    assistant.ask = { _, _ in [pick] }
    _ = await assistant.run(back) { panel.current() }
    assistant.cancel()
    try require(assistant.suggestions(for: back).isEmpty, "Picks outlived the panel closing")
}

/// Holds an async read open until the check lets it finish.
@MainActor
private final class Gate<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?
    private var value: Value?

    func wait() async -> Value {
        if let value { return value }
        return await withCheckedContinuation { continuation = $0 }
    }

    /// Returns once a read is waiting on the gate.
    func reached() async {
        while continuation == nil, value == nil { await Task.yield() }
    }

    func open(_ value: Value) {
        self.value = value
        continuation?.resume(returning: value)
        continuation = nil
    }
}
