import AppKit
import Observation
import ServiceManagement
import TesseraCore

/// Settings state that arrives late: display changes, availability, Login Items, the CLI link and model answers.
/// Each check holds a read open, changes what it depends on, then lets the read finish. No real inference runs.
@MainActor
func verifySettingsSeams() throws {
    try verifyDisplaySnapshot()
    try verifyCatalogueTruncation()
    try verifyCacheObservation()
    try runAsync { try await verifyLateAnswers() }
    print("PASS display snapshot, truncation, cache observation and late-answer checks")
}

/// A display-specific shortcut matches while its display is connected and stops matching once it is gone.
@MainActor
private func verifyDisplaySnapshot() throws {
    let real = ScreenNames.Snapshot.current()
    defer { ScreenNames.refresh(real) }
    guard let context = real.connected.first?.context else { print("SKIP display snapshot: no display"); return }
    var named = real
    named.connected = [("Studio Display", context)]
    ScreenNames.refresh(named)
    var hotkeys = TesseraSettings.defaults.hotkeys
    guard let index = hotkeys.firstIndex(where: { if case .apply = $0.command { true } else { false } }),
          case .apply(let target, _) = hotkeys[index].command else { throw FixtureFailure(detail: "No apply shortcut") }
    hotkeys[index].command = .apply(target, display: .id(context.id.storageKey))
    let title = hotkeys[index].command.summary
    try require(title.hasSuffix(" on Studio Display"), "Display shortcut was named \(title)")

    let cache = SearchResultsCache()
    let connected = cache.snapshot(.init(query: title, hotkeys: hotkeys), suggestions: [])
    try require(connected.direct.contains { $0.title == title }, "Connected display shortcut did not match")
    let before = ScreenNames.revision
    let tracked = Flag()
    withObservationTracking { _ = hotkeys[index].command.summary } onChange: { tracked.set() }
    ScreenNames.refresh(ScreenNames.Snapshot(screens: real.screens, connected: []))
    try require(tracked.value && ScreenNames.revision != before, "A display summary did not observe the disconnect")
    let gone = cache.snapshot(.init(query: title, hotkeys: hotkeys), suggestions: [])
    try require(!gone.direct.contains { $0.title == title }, "Cached results kept a disconnected display's shortcut")
    try require(hotkeys[index].command.summary.hasSuffix("disconnected display"), "Summary missed the disconnect")
}

/// Hiding the Apple Intelligence row on older systems never hides that the list was cut short.
@MainActor
private func verifyCatalogueTruncation() throws {
    let hidden = "general/Apple Intelligence search"
    var sawHiddenRow = false
    for query in ["apple", "intelligence search", "search", "settings window", "a", "show", "window", "on"] {
        let every = SettingsSearch.results(for: query, limit: 1_000)
        sawHiddenRow = sawHiddenRow || every.prefix(21).contains { $0.id == hidden }
        for supportsAI in [false, true] {
            let expected = every.filter { supportsAI || $0.id != hidden }
            let shown = SearchResultsCache.catalogue(for: query, supportsAI: supportsAI)
            try require(shown.entries == Array(expected.prefix(SearchResultsCache.displayLimit))
                        && shown.truncated == (expected.count > SearchResultsCache.displayLimit),
                        "Truncation was wrong for \(query) (AI \(supportsAI))")
        }
    }
    try require(sawHiddenRow, "No query exercised the hidden Apple Intelligence row")
}

/// Mounted rows observe the caches, so dropping one redraws them instead of leaving old names and icons.
@MainActor
private func verifyCacheObservation() throws {
    let appTracked = Flag()
    withObservationTracking { _ = AppInfoCache.name(for: "com.apple.finder") } onChange: { appTracked.set() }
    AppInfoCache.invalidate()
    try require(appTracked.value, "App names did not observe the cache being dropped")
    let keyTracked = Flag()
    withObservationTracking { _ = KeyNames.name(for: 0) } onChange: { keyTracked.set() }
    KeyboardLayout.shared.revision &+= 1
    try require(keyTracked.value, "Key names did not observe an input source change")
}

/// A read that finishes after something it depends on changed is dropped.
@MainActor
private func verifyLateAnswers() async throws {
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
    _ = await first.value
    try require(availability.isAvailable, "An older availability read won")

    try await verifyAssistantRuns()
}

/// What the search panel would read now, changed by the checks while an answer is on its way.
@MainActor
private final class PanelState {
    var hotkeys = TesseraSettings.defaults.hotkeys
    var enabled = true
    var direct: [SettingsEntry] = []
    var warmed = 0
    let query = "stop windows touching each other"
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

/// Set by an observation callback, which may run off the main actor.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    var value: Bool { lock.withLock { raised } }
    func set() { lock.withLock { raised = true } }
}

/// Runs `body` on the main actor, turning the run loop until it finishes.
@MainActor
private func runAsync(_ body: @escaping @MainActor () async throws -> Void) throws {
    var outcome: Result<Void, Error>?
    Task { @MainActor in
        do { try await body(); outcome = .success(()) } catch { outcome = .failure(error) }
    }
    let deadline = Date().addingTimeInterval(20)
    while outcome == nil, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    guard let outcome else { throw FixtureFailure(detail: "Async checks timed out") }
    try outcome.get()
}
