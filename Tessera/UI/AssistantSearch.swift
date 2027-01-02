import Observation
import TesseraCore

/// Whether Apple Intelligence can answer, as last read off the main actor. Views read this; none asks the system
/// while it draws, types or hovers.
@MainActor
@Observable
final class AssistantAvailability {
    static let shared = AssistantAvailability()

    private(set) var isAvailable = false
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var inFlightRefresh: (id: Int, task: Task<Bool, Never>)?
    @ObservationIgnored private var displayCheck: Task<Void, Never>?
    /// Asks the system off the main actor. Checks replace it, so no check depends on this Mac's hardware.
    @ObservationIgnored var read: () async -> Bool = { await SettingsAssistant.readAvailability() }

    /// Reads availability again. Concurrent default callers coalesce onto one in-flight read so opening the
    /// search panel and running a query simultaneously both receive the result; custom injected readers run
    /// independently so older superseded reads return false and publish nothing.
    @discardableResult
    func refresh(read: (() async -> Bool)? = nil) async -> Bool {
        if read == nil, let current = inFlightRefresh, current.id == reads {
            let available = await current.task.value
            return Task.isCancelled ? false : available
        }
        reads &+= 1
        let mine = reads
        if let custom = read {
            inFlightRefresh = nil
            let available = await custom()
            guard !Task.isCancelled, mine == reads else { return false }
            if available != isAvailable { isAvailable = available }
            return available
        }
        let reader = self.read
        let task = Task { @MainActor [weak self] in
            let available = await reader()
            guard let self else { return false }
            if self.inFlightRefresh?.id == mine { self.inFlightRefresh = nil }
            guard mine == self.reads else { return false }
            if available != self.isAvailable { self.isAvailable = available }
            return available
        }
        inFlightRefresh = (mine, task)
        let available = await task.value
        guard !Task.isCancelled, mine == reads else { return false }
        return available
    }

    /// For a control that only shows availability, such as the search switch opened straight from Shortcuts:
    /// one read at a time, shared by every caller, and apart from the session warm-up and inference gate.
    func refreshForDisplay() {
        guard displayCheck == nil else { return }
        displayCheck = Task { [weak self] in
            await self?.refresh()
            self?.displayCheck = nil
        }
    }
}

/// The on-device model's part of one search panel: when to ask, and whether an answer still applies when it
/// arrives. Owns the panel's warm session, so a panel closing while another opens never takes the new one's.
@MainActor
@Observable
final class AssistantSearch {
    /// Everything a search depends on. A change to any of it restarts the search and drops the old picks: the
    /// query, the shortcuts and displays its local results come from, and the Apple Intelligence switch.
    struct Run: Equatable {
        let inputs: SearchResultsCache.Inputs
        let usesAppleIntelligence: Bool
        var query: String { inputs.query }
    }

    private(set) var thinking = false
    @ObservationIgnored private var picks: [SettingsEntry] = []
    private(set) var pickedRun: Run?
    @ObservationIgnored private var generation = 0

    @ObservationIgnored var debounce: Duration = .milliseconds(500)
    @ObservationIgnored var checkAvailability: @MainActor () async -> Bool = { await AssistantAvailability.shared.refresh() }
    @ObservationIgnored var ask: @MainActor (String, AnyObject) async -> [SettingsEntry]? = { query, owner in
        await SettingsAssistant.suggest(for: query, owner: owner)
    }
    @ObservationIgnored var prewarm: @MainActor (AnyObject) -> Void = { SettingsAssistant.prewarm(owner: $0) }

    /// The model's picks while they still answer `run`.
    func suggestions(for run: Run) -> [SettingsEntry] {
        run.usesAppleIntelligence && pickedRun == run ? picks : []
    }

    /// Asks the model about `run` once typing pauses, if the local results leave room for it. `current` reads the
    /// panel now: the run it would start and the local results. Both are checked again after the pause and after
    /// the answer, so a late answer never replaces a newly matching shortcut, display or preference.
    /// True when picks were published.
    @discardableResult
    func run(_ run: Run, current: () -> (run: Run, local: SearchResultsCache.Snapshot)) async -> Bool {
        generation += 1
        let mine = generation
        thinking = false
        // A new run supersedes every earlier answer, so returning to an older query asks again rather than
        // showing picks from before. Picks already belong to another run, so nothing on screen moves.
        dropPicks()
        func stillCurrent() -> SearchResultsCache.Snapshot? {
            guard !Task.isCancelled, mine == generation else { return nil }
            let now = current()
            return now.run == run && now.local.direct.isEmpty ? now.local : nil
        }
        guard run.usesAppleIntelligence, let local = stillCurrent(),
              SettingsAssistant.shouldAsk(run.query, localResults: local.local.count) else { return false }
        try? await Task.sleep(for: debounce)
        guard stillCurrent() != nil, await checkAvailability(), let ready = stillCurrent() else { return false }
        // The loading row shows only without local matches, so instant local results never bounce.
        if ready.local.isEmpty { thinking = true }
        let answer = await ask(run.query, self)
        if mine == generation { thinking = false }
        guard stillCurrent() != nil, let answer else { return false }
        picks = answer
        pickedRun = run
        // Warm the next search only after a real answer, never straight after a timeout or error.
        prewarm(self)
        return true
    }

    /// Stops listening for answers to earlier runs, for when the panel closes or the switch is turned off.
    func cancel() {
        generation += 1
        thinking = false
        dropPicks()
    }

    private func dropPicks() {
        picks = []
        if pickedRun != nil { pickedRun = nil }
    }
}
