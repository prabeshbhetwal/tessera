import AppKit
import Observation
import TesseraCore

/// Settings state that arrives late: display changes, availability, Login Items, the CLI link and model answers.
/// Each check holds a read open, changes what it depends on, then lets the read finish. No real inference runs.
@MainActor
func verifySettingsSeams() throws {
    try verifyDisplaySnapshot()
    try verifyCatalogueTruncation()
    try verifyCacheObservation()
    try verifyStageGripDrag()
    try runAsync { try await verifyLateAnswers() }
    print("PASS display snapshot, truncation, cache observation, stage grip and late-answer checks")
}

/// Runs before anything reads display names: a display change landing after the first refresh, before any view
/// has asked for a name, still replaces the seeded snapshot.
@MainActor
func verifyScreenNamesBootstrap() throws {
    var seeded = ScreenNames.Snapshot.current()
    seeded.screens = seeded.screens.map { .init(name: "Seeded \($0.name)", frame: $0.frame) }
    ScreenNames.refresh(seeded)
    let first = ScreenNames.revision
    NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    try require(ScreenNames.revision != first, "A display change before the first picker was missed")
    if let frame = seeded.screens.first?.frame {
        try require(ScreenNames.name(frame: frame)?.hasPrefix("Seeded ") == false, "Seeded display names outlived a change")
    }
    print("PASS a display change before the first picker replaces the seeded names")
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
    // Explicit precondition: "wi" matches more than a full list, with the hidden row among the first 21, so the
    // overflow indicator must survive dropping it.
    let wide = SettingsSearch.results(for: "wi", limit: 1_000)
    try require(wide.count > SearchResultsCache.displayLimit + 1
                && wide.prefix(SearchResultsCache.displayLimit + 1).contains { $0.id == hidden },
                "Precondition: \"wi\" no longer has \(SearchResultsCache.displayLimit + 1)+ matches with the AI row early")
    let older = SearchResultsCache.catalogue(for: "wi", supportsAI: false)
    try require(older.truncated && older.entries.count == SearchResultsCache.displayLimit
                && !older.entries.contains { $0.id == hidden }, "Hiding the AI row lost the overflow for \"wi\"")
}

/// A stage-grip drag releases its Esc monitor, hold and deferred save exactly once however it stops.
@MainActor
private func verifyStageGripDrag() throws {
    var log: [String] = []
    let actions = StageGripDrag.Actions(begin: { log.append("begin") }, change: { log.append("change \(Int($0))") },
                                        cancel: { log.append("cancel") }, end: { log.append("end") },
                                        hold: { log.append($0 ? "hold" : "release") })
    let drag = StageGripDrag()
    // Release, then SwiftUI resetting the same gesture: one release.
    drag.changed(4, actions: actions); drag.changed(8, actions: actions); drag.ended(); drag.ended()
    try require(log == ["hold", "begin", "change 4", "change 8", "end", "release"], "Release: \(log)")
    // Esc puts back the start, releases at once, and the rest of that gesture doesn't start a new drag.
    log = []
    drag.changed(3, actions: actions); drag.escape(); drag.escape(); drag.changed(9, actions: actions); drag.ended()
    try require(log == ["hold", "begin", "change 3", "cancel", "end", "release"], "Esc: \(log)")
    // Losing focus keeps the value reached and releases once; the next gesture starts afresh.
    log = []
    drag.changed(2, actions: actions)
    NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil)
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    drag.changed(6, actions: actions); drag.ended()
    try require(log == ["hold", "begin", "change 2", "end", "release"], "Losing focus: \(log)")
    log = []
    drag.changed(1, actions: actions); drag.ended()
    try require(log == ["hold", "begin", "change 1", "end", "release"] && !drag.isDragging, "Next drag: \(log)")
    // Once released, Esc and losing focus do nothing.
    log = []
    drag.escape()
    NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil)
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    try require(log.isEmpty, "A finished drag still listened: \(log)")
}

/// Mounted rows observe the caches, so dropping one redraws them instead of leaving old names and icons.
@MainActor
private func verifyCacheObservation() throws {
    let appTracked = Flag()
    withObservationTracking { _ = AppInfoCache.name(for: "com.apple.finder") } onChange: { appTracked.set() }
    AppInfoCache.invalidate()
    try require(appTracked.value, "App names did not observe the cache being dropped")
    // Returning to Tessera, after an install elsewhere, looks apps up again.
    _ = AppInfoCache.name(for: "com.apple.finder")
    let beforeActive = AppInfoCache.revision
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    try require(AppInfoCache.revision != beforeActive, "App names survived Tessera becoming active again")
    let keyTracked = Flag()
    withObservationTracking { _ = KeyNames.name(for: 0) } onChange: { keyTracked.set() }
    KeyboardLayout.shared.revision &+= 1
    try require(keyTracked.value, "Key names did not observe an input source change")
}

/// Set by an observation callback, which may run off the main actor.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    var value: Bool { lock.withLock { raised } }
    func set() { lock.withLock { raised = true } }
}

/// Runs `body` on the main actor, turning the run loop until it finishes.
@MainActor
func runAsync(_ body: @escaping @MainActor () async throws -> Void) throws {
    var outcome: Result<Void, Error>?
    Task { @MainActor in
        do { try await body(); outcome = .success(()) } catch { outcome = .failure(error) }
    }
    let deadline = Date().addingTimeInterval(20)
    while outcome == nil, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    guard let outcome else { throw FixtureFailure(detail: "Async checks timed out") }
    try outcome.get()
}
