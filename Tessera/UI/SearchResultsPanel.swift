import AppKit
import SwiftUI
import TesseraCore

/// The title bar search's results, dropped down under the field. The on-device model's best matches come first, then
/// the rest grouped by pane under that pane's icon, panes in the order of their best match. ↑ ↓ and Return in the
/// field move and open, and so does the pointer. An on/off setting carries its own switch, so it can be flipped right
/// here; anything else opens its pane, scrolled to the row and highlighted.
struct SearchResultsPanel: View {
    @Bindable var model: SettingsModel
    @Bindable var navigation: SettingsNavigation
    var availableWidth: CGFloat = Self.width
    var availableHeight: CGFloat = 720
    /// Settings the on-device model picked for a phrase the local search can't fully read.
    @State private var suggested: [SettingsEntry] = []
    @State private var thinking = false
    @State private var assistantAvailable = false
    @State private var localSearch = LocalSearch()
    private var localMatch: (entries: [SettingsEntry], truncated: Bool) { localSearch.results(for: trimmed) }
    private var local: [SettingsEntry] {
        let direct = SettingsDirectMatches.results(for: trimmed, settings: model.settings)
        let ids = Set(direct.map(\.id))
        return direct + localMatch.entries.filter { !ids.contains($0.id) }
    }
    @State private var suggestedQuery = ""
    private var currentSuggestions: [SettingsEntry] { usesAppleIntelligence && suggestedQuery == trimmed ? suggested : [] }
    @State private var selection: String?
    /// The rows' measured height; the list is that tall, up to `maxListHeight`.
    @State private var rowsHeight: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 440
    /// The title bar's search field, centred over the panel.
    static let fieldWidth: CGFloat = 320
    private var panelWidth: CGFloat { min(Self.width, availableWidth) }
    private var maxListHeight: CGFloat { max(1, min(420, availableHeight - 40)) }

    private var usesAppleIntelligence: Bool { model.settings.searchUsesAppleIntelligence }
    private var trimmed: String { navigation.query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searchRun: SearchRun { SearchRun(query: trimmed, usesAppleIntelligence: usesAppleIntelligence) }

    /// Local matches the model didn't already pick, by pane.
    private var groups: [ResultGroup] {
        let picked = Set(currentSuggestions.map(\.id))
        var groups: [ResultGroup] = []
        for entry in local where !picked.contains(entry.id) {
            if let i = groups.firstIndex(where: { $0.pane == entry.pane }) { groups[i].entries.append(entry) }
            else { groups.append(ResultGroup(pane: entry.pane, entries: [entry])) }
        }
        return groups
    }

    /// Every result in the order shown, for ↑ ↓.
    private var ordered: [SettingsEntry] { currentSuggestions + groups.flatMap(\.entries) }

    private var focusedResult: String? {
        let entries = ordered
        return entries.first(where: { $0.id == selection })?.id ?? entries.first?.id
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let run = searchRun
        let empty = ordered.isEmpty && !thinking
        VStack(spacing: 0) {
            // Typing between "no matches" and some cross-fades; the results' height itself never animates, so typing
            // doesn't make the panel wobble.
            if empty { noMatches.transition(.opacity) } else { list.transition(.opacity) }
            Divider()
            footer
        }
        .animation(reduceMotion ? nil : SettingsMotion.quick, value: empty)
        .frame(width: panelWidth)
        // Solid, a step up from the window: a translucent material let the pane's controls smear through.
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(shape)
        .overlay(shape.strokeBorder(.separator, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.2), radius: 20, y: 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search results")
        .onAppear {
            assistantAvailable = SettingsAssistant.isAvailable
            if usesAppleIntelligence && assistantAvailable { SettingsAssistant.prewarm() }
        }
        .onChange(of: navigation.searchKey) { _, key in
            switch key.action {
            case .move(let step): move(step)
            case .open: open(focusedResult)
            case .flip: flip(focusedResult)
            }
        }
        // The switch is part of the identity: turning it off cancels a model request and drops its picks.
        .task(id: run) {
            guard !Task.isCancelled, searchRun == run else { return }
            suggested = []
            selection = nil
            thinking = false
            let available = SettingsAssistant.isAvailable
            assistantAvailable = available
            guard run.usesAppleIntelligence, available,
                  SettingsDirectMatches.results(for: trimmed, settings: model.settings).isEmpty,
                  SettingsAssistant.shouldAsk(run.query, localResults: local.count) else { return }
            // Wait for a pause in typing before starting inference (never shift local rows while the user types).
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, searchRun == run else { return }
            // Only show the loading row when there are no local matches yet so instant local results never bounce.
            if local.isEmpty { thinking = true }
            let picks = await SettingsAssistant.suggest(for: run.query)
            guard !Task.isCancelled, searchRun == run else { return }
            let previousSelection = selection
            suggestedQuery = run.query
            suggested = picks
            if let previousSelection, ordered.contains(where: { $0.id == previousSelection }) {
                selection = previousSelection
            } else {
                selection = nil
            }
            thinking = false
        }
    }

    /// Sized to the results; past `maxListHeight` they scroll. Until the rows are measured, a close estimate.
    private var list: some View {
        let estimate = CGFloat(ordered.count) * 44 + CGFloat(groups.count + (currentSuggestions.isEmpty ? 0 : 1)) * 30 + 12
        return ScrollViewReader { proxy in
            ScrollView {
                rows.onGeometryChange(for: CGFloat.self, of: \.size.height) { rowsHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(rowsHeight ?? estimate, maxListHeight))
            .onChange(of: selection) { _, id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { proxy.scrollTo(id) }
            }
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 1) {
            if thinking || !currentSuggestions.isEmpty {
                GroupHeader(title: "Best match") { Image(systemName: "sparkle") }
                ForEach(currentSuggestions) { row($0, showsPane: true) }
                if thinking {
                    Label("Reading your search…", systemImage: "sparkle")
                        .foregroundStyle(.secondary)
                        .symbolEffect(.pulse, isActive: !reduceMotion)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                }
            }
            ForEach(groups) { group in
                let pane = SettingsPane(key: group.pane) ?? .general
                GroupHeader(title: pane.title) { PaneIcon(pane: pane, size: 16) }
                ForEach(group.entries) { row($0, showsPane: false) }
            }
        }
        .padding(6)
    }

    private func row(_ entry: SettingsEntry, showsPane: Bool) -> some View {
        let quick = SearchQuickToggles.switch(for: entry)
        return ResultRow(
            entry: entry, query: trimmed, showsPane: showsPane, selected: focusedResult == entry.id,
            availability: SettingsDirectMatches.availability(entry, settings: model.settings),
            isOn: quick.map { quick in
                Binding(get: { model.settings[keyPath: quick.path] }, set: {
                    if let anchor = entry.anchor { navigation.inspect(anchor, in: entry.pane) }
                    model.settings[keyPath: quick.path] = $0
                })
            },
            switchEnabled: quick?.enabled(model.settings) ?? true,
            onOpen: { open(entry.id) }
        )
        .id(entry.id)
        .onHover { if $0 { selection = entry.id } }
    }

    private var noMatches: some View {
        VStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 2)
            Text("No settings match \u{201C}\(trimmed)\u{201D}").font(.headline).lineLimit(2)
            Text("Try another word, such as colour or shortcut.").font(.callout).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
    }

    private var footer: some View {
        let active = ordered.first { $0.id == focusedResult }
        let switchAvailable = active.flatMap { SearchQuickToggles.switch(for: $0) }?.enabled(model.settings) == true
        return Group {
            if active == nil {
                KeyHint(keys: ["esc"], action: "Clear")
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if panelWidth >= 370 {
                HStack(spacing: 11) {
                    KeyHint(keys: ["↑", "↓"], action: "Move")
                    KeyHint(keys: ["↩"], action: "Open")
                    if switchAvailable { KeyHint(keys: ["⌥", "↩"], action: "Switch") }
                    KeyHint(keys: ["esc"], action: "Clear")
                    Spacer(minLength: 0)
                    if localMatch.truncated {
                        Text("Top 20").foregroundStyle(.tertiary)
                    }
                    if usesAppleIntelligence, assistantAvailable {
                        Image(systemName: "sparkle").help("Apple Intelligence search")
                    }
                }
            } else {
                Text(switchAvailable ? "↑ ↓ Move · ↩ Open · ⌥↩ Switch · Esc Clear" : "↑ ↓ Move · ↩ Open · Esc Clear")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        // The same keys are announced with the field; the footer only shows them.
        .accessibilityHidden(true)
    }

    /// ↑ ↓ in the search field step through the results without leaving the field.
    private func move(_ step: Int) {
        let ids = ordered.map(\.id)
        guard !ids.isEmpty else { return }
        let current = focusedResult.flatMap { ids.firstIndex(of: $0) } ?? 0
        selection = ids[min(max(current + step, 0), ids.count - 1)]
        if let entry = ordered.first(where: { $0.id == selection }) {
            let pane = SettingsPane(key: entry.pane)?.title ?? entry.pane
            AccessibilityNotification.Announcement("\(entry.title), \(pane)").post()
        }
    }

    /// ⌥Return: flips the result's switch where it has one the pane would let change, and says the new state.
    private func flip(_ id: String?) {
        guard let id, let entry = ordered.first(where: { $0.id == id }),
              let quick = SearchQuickToggles.switch(for: entry), quick.enabled(model.settings)
        else { NSSound.beep(); return }
        selection = id
        if let anchor = entry.anchor { navigation.inspect(anchor, in: entry.pane) }
        model.settings[keyPath: quick.path].toggle()
        AccessibilityNotification.Announcement("\(entry.title), \(model.settings[keyPath: quick.path] ? "on" : "off")").post()
    }

    /// Opens the result's pane at its row and folds the results away; the search text stays to come back to.
    private func open(_ id: String?) {
        guard let id, let entry = ordered.first(where: { $0.id == id }) else { return }
        selection = id
        navigation.reveal(entry)
        navigation.closeResults()
    }
}

/// Cached for the panel's lifetime; reads do not publish SwiftUI changes during layout.
@MainActor
private final class LocalSearch {
    private static let displayLimit = 20
    private var query = ""
    private var matches: [SettingsEntry] = []
    private var truncated = false

    func results(for query: String) -> (entries: [SettingsEntry], truncated: Bool) {
        if self.query != query {
            self.query = query
            let supportsAI = SettingsAssistant.supportsOS
            let raw = SettingsSearch.results(for: query, limit: Self.displayLimit + 1)
                .filter { supportsAI || $0.id != "general/Apple Intelligence search" }
            truncated = raw.count > Self.displayLimit
            matches = Array(raw.prefix(Self.displayLimit))
        }
        return (matches, truncated)
    }
}

/// What a search depends on; a change to either restarts it.
private struct SearchRun: Equatable {
    let query: String
    let usesAppleIntelligence: Bool
}

private struct ResultGroup: Identifiable {
    let pane: String
    var entries: [SettingsEntry]
    var id: String { pane }
}
