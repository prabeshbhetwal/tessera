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
    /// The on-device model's picks for a phrase the local search can't fully read, and this panel's warm session.
    @State private var assistant = AssistantSearch()
    @State private var localSearch = SearchResultsCache()
    /// Results, groups and order, worked out once per query, model picks, shortcut list and display snapshot.
    private var results: SearchResultsCache.Snapshot {
        localSearch.snapshot(inputs, suggestions: currentSuggestions)
    }
    private var currentSuggestions: [SettingsEntry] { assistant.suggestions(for: searchRun) }
    private var thinking: Bool { assistant.thinking }
    private var assistantAvailable: Bool { AssistantAvailability.shared.isAvailable }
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
    private var inputs: SearchResultsCache.Inputs {
        SearchResultsCache.Inputs(query: trimmed, hotkeys: model.settings.hotkeys)
    }
    private var searchRun: AssistantSearch.Run {
        AssistantSearch.Run(inputs: inputs, usesAppleIntelligence: usesAppleIntelligence)
    }

    /// The selected result while it is still listed, otherwise the first.
    private var focusedResult: String? { results.focused(selection)?.id }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let run = searchRun
        let current = results
        let focused = current.focused(selection)
        let empty = current.ordered.isEmpty && !thinking
        VStack(spacing: 0) {
            // Typing between "no matches" and some cross-fades; the results' height itself never animates, so typing
            // doesn't make the panel wobble.
            if empty { noMatches.transition(.opacity) } else { list(current, focused: focused?.id).transition(.opacity) }
            Divider()
            footer(current, focused: focused)
        }
        .animation(reduceMotion ? nil : SettingsMotion.quick, value: empty)
        .frame(width: panelWidth)
        // Solid, a step up from the window: a translucent material let the pane's controls smear through.
        .clipShape(shape)
        // Cast by the opaque backing shape, so scrolling results never re-renders them for the shadow.
        .background { shape.fill(Color(nsColor: .controlBackgroundColor)).shadow(color: .black.opacity(0.2), radius: 20, y: 10) }
        .overlay(shape.strokeBorder(.separator, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search results")
        // Apple Intelligence is asked about only once the person has turned it on, and never while the panel draws.
        .task(id: usesAppleIntelligence) {
            guard usesAppleIntelligence else { assistant.cancel(); SettingsAssistant.discardPrewarmed(owner: assistant); return }
            let available = await AssistantAvailability.shared.refresh()
            guard !Task.isCancelled, usesAppleIntelligence, available else { return }
            SettingsAssistant.prewarm(owner: assistant)
        }
        .onDisappear {
            assistant.cancel()
            SettingsAssistant.discardPrewarmed(owner: assistant)
        }
        .onChange(of: navigation.searchKey) { _, key in
            switch key.action {
            case .move(let step): move(step)
            case .open: open(focusedResult)
            case .flip: flip(focusedResult)
            }
        }
        // Any input the results depend on is part of the identity: a change cancels a model request and drops its picks.
        .task(id: run) {
            guard !Task.isCancelled, searchRun == run else { return }
            if selection != nil { selection = nil }
            let published = await assistant.run(run) { (searchRun, results) }
            if published, let selected = selection, results.focused(selected)?.id != selected { selection = nil }
        }
    }

    /// Sized to the results; past `maxListHeight` they scroll. Until the rows are measured, a close estimate.
    private func list(_ results: SearchResultsCache.Snapshot, focused: String?) -> some View {
        let estimate = CGFloat(results.ordered.count) * 44 + CGFloat(results.groups.count + (currentSuggestions.isEmpty ? 0 : 1)) * 30 + 12
        return ScrollViewReader { proxy in
            ScrollView {
                rows(results, focused: focused).onGeometryChange(for: CGFloat.self, of: \.size.height) { rowsHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(rowsHeight ?? estimate, maxListHeight))
            .onChange(of: selection) { _, id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { proxy.scrollTo(id) }
            }
        }
    }

    private func rows(_ results: SearchResultsCache.Snapshot, focused: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if thinking || !currentSuggestions.isEmpty {
                GroupHeader(title: "Best match") { Image(systemName: "sparkle") }
                ForEach(currentSuggestions) { row($0, showsPane: true, focused: focused) }
                if thinking {
                    Label("Reading your search…", systemImage: "sparkle")
                        .foregroundStyle(.secondary)
                        .symbolEffect(.pulse, isActive: !reduceMotion)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                }
            }
            ForEach(results.groups) { group in
                let pane = SettingsPane(key: group.pane) ?? .general
                GroupHeader(title: pane.title) { PaneIcon(pane: pane, size: 16) }
                ForEach(group.entries) { row($0, showsPane: false, focused: focused) }
            }
        }
        .padding(6)
    }

    private func row(_ entry: SettingsEntry, showsPane: Bool, focused: String?) -> some View {
        let quick = SearchQuickToggles.switch(for: entry)
        return ResultRow(
            entry: entry, query: trimmed, showsPane: showsPane, selected: focused == entry.id,
            availability: SettingsDirectMatches.availability(
                entry, settings: model.settings,
                hasRememberedDesks: model.hasDeskFile || !model.deskMemory.desks.isEmpty),
            isOn: quick.map { quick in
                Binding(get: { model.settings[keyPath: quick.path] }, set: {
                    if let anchor = entry.anchor { navigation.inspect(anchor, in: entry.pane) }
                    quick.set($0, on: model)
                })
            },
            switchEnabled: quick?.enabled(model.settings) ?? true,
            onOpen: { open(entry.id) }
        )
        .id(entry.id)
        .onHover { if $0 { selection = entry.id } }
        // The Apple Intelligence switch can show before General ever read availability; check once it appears.
        .task(id: entry.id) { if entry.id == Self.assistantSwitchID { AssistantAvailability.shared.refreshForDisplay() } }
    }

    private static let assistantSwitchID = "general/Apple Intelligence search"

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

    private func footer(_ results: SearchResultsCache.Snapshot, focused active: SettingsEntry?) -> some View {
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
                    if results.truncated {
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
        let current = results
        guard !current.ordered.isEmpty else { return }
        let index = current.focused(selection).flatMap { current.positions[$0.id] } ?? 0
        let entry = current.ordered[min(max(index + step, 0), current.ordered.count - 1)]
        selection = entry.id
        let pane = SettingsPane(key: entry.pane)?.title ?? entry.pane
        AccessibilityNotification.Announcement("\(entry.title), \(pane)").post()
    }

    /// ⌥Return: flips the result's switch where it has one the pane would let change, and says the new state.
    private func flip(_ id: String?) {
        guard let id, let entry = results.focused(id), entry.id == id,
              let quick = SearchQuickToggles.switch(for: entry), quick.enabled(model.settings)
        else { NSSound.beep(); return }
        selection = id
        if let anchor = entry.anchor { navigation.inspect(anchor, in: entry.pane) }
        quick.set(!model.settings[keyPath: quick.path], on: model)
        AccessibilityNotification.Announcement("\(entry.title), \(model.settings[keyPath: quick.path] ? "on" : "off")").post()
    }

    /// Opens the result's pane at its row and folds the results away; the search text stays to come back to.
    private func open(_ id: String?) {
        guard let id, let entry = results.focused(id), entry.id == id else { return }
        selection = id
        navigation.reveal(entry)
        navigation.closeResults()
    }
}
