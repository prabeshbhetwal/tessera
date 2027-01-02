import SwiftUI
import TesseraCore

/// Ordered list of targets per named cycle (spec §6). Steps reorder with ⌘↑ / ⌘↓.
struct CyclesEditor: View {
    @Binding var cycles: [Cycle]
    var showPreview: () -> Void = {}
    var recordedShortcuts: Set<String> = []
    var openShortcut: ((String) -> Void)?
    @Environment(\.settingsInspector) private var inspector
    @FocusState private var focusedStep: StepID?
    @State private var removingCycle: Int?

    static let info = "Press the shortcut again within two seconds on the same window to advance. After the last step, the cycle starts again. Reorder steps with the arrows, or select a step’s number and press ⌘↑ or ⌘↓. Renaming a cycle updates its shortcuts. Removing a cycle disables its shortcuts."

    private struct StepID: Hashable {
        let cycle: Int
        let step: Int
    }

    var body: some View {
        ForEach(cycles.indices, id: \.self) { c in
            let cycle = cycleBinding(c)
            Section {
                CycleNameField(
                    name: cycle.name,
                    otherNames: Set(cycles.enumerated().compactMap { $0.offset == c ? nil : $0.element.name })
                )
                DisplaySelectorEditor(title: "Display", selector: cycle.display)
                if let openShortcut {
                    let name = cycles[c].name
                    let title = recordedShortcuts.contains(name) ? "Edit Shortcut…" : "Set Shortcut…"
                    Button(title) { openShortcut(name) }
                        .accessibilityLabel("\(title) for \(name)")
                        .accessibilityIdentifier("cycle-shortcut-\(name)")
                }
                ForEach(cycles[c].steps.indices, id: \.self) { s in
                    stepRow(cycle: c, step: s)
                }
                HStack {
                    Button("Add Step") { cycles[c].steps.append(.action(.maximize)) }
                    Spacer()
                }
                if cycles[c].steps.isEmpty { Caption("A cycle with no steps does nothing.") }
                Button("Remove Cycle…", role: .destructive) { removingCycle = c }
                    .confirmationDialog(
                        "Remove the cycle \u{201C}\(cycles.indices.contains(c) ? cycles[c].name : "")\u{201D}?",
                        isPresented: Binding(get: { removingCycle == c }, set: { if !$0 { removingCycle = nil } }),
                        titleVisibility: .visible
                    ) {
                        Button("Remove Cycle", role: .destructive) {
                            if cycles.indices.contains(c) { cycles.remove(at: c) }
                        }
                    }
            } header: {
                HStack {
                    Text("Cycle “\(cycles[c].name)”")
                    Spacer()
                    if inspector != nil {
                        Button("Show in Preview") {
                            inspectCycle(at: c)
                            showPreview()
                        }
                            .buttonStyle(.link)
                            .accessibilityLabel("Show \(cycles[c].name) in live preview")
                    }
                }
            }
            .onHover { over in if over { inspectCycle(at: c) } }
        }
        .onChange(of: focusedStep) { _, focused in
            if let focused { inspectCycle(at: focused.cycle) }
        }
        Section {
            HStack {
                Button("Add Cycle", action: addCycle)
                Spacer()
            }
        }
    }

    private func stepRow(cycle c: Int, step s: Int) -> some View {
        let count = cycles[c].steps.count
        let number = Text("\(s + 1).")
            .monospacedDigit()
            .frame(width: 24, alignment: .trailing)
            .padding(2)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(
                focusedStep == StepID(cycle: c, step: s) ? Color.accentColor : .clear, lineWidth: 1.5))
            .focusable(interactions: .edit)
            .focusEffectDisabled()
            .focused($focusedStep, equals: StepID(cycle: c, step: s))
            .accessibilityLabel("Step \(s + 1) of \(count): \(cycles[c].steps[s].previewSummary)")
            .accessibilityAction(named: "Move up") { move(cycle: c, step: s, by: -1) }
            .accessibilityAction(named: "Move down") { move(cycle: c, step: s, by: 1) }
        let editor = TargetEditor(target: stepBinding(cycle: c, step: s))
        let actions = HStack {
            Button { move(cycle: c, step: s, by: -1) } label: { Image(systemName: "chevron.up") }
                .disabled(s == 0)
                .accessibilityLabel("Move step \(s + 1) up")
                .help("Move step up")
            Button { move(cycle: c, step: s, by: 1) } label: { Image(systemName: "chevron.down") }
                .disabled(s == count - 1)
                .accessibilityLabel("Move step \(s + 1) down")
                .help("Move step down")
            Button { cycles[c].steps.remove(at: s) } label: { Image(systemName: "minus.circle") }
                .accessibilityLabel("Remove step \(s + 1)")
                .help("Remove step")
        }
        return ViewThatFits(in: .horizontal) {
            HStack {
                number
                editor
                Spacer(minLength: 0)
                actions
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack { number; Spacer(); actions }
                editor
            }
        }
        .buttonStyle(.borderless)
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            guard press.modifiers.contains(.command) else { return .ignored }
            move(cycle: c, step: s, by: press.key == .upArrow ? -1 : 1)
            return .handled
        }
    }

    private func inspectCycle(at index: Int) {
        guard cycles.indices.contains(index), inspector?.pane == .cycles else { return }
        if inspector?.cycleName != cycles[index].name { inspector?.cycleName = cycles[index].name }
        if inspector?.inspectedEntry != nil { inspector?.inspectedEntry = nil }
    }

    // Index-checked bindings: a row can be re-evaluated once more after its cycle or step is removed.
    private func cycleBinding(_ c: Int) -> Binding<Cycle> {
        Binding(
            get: { cycles.indices.contains(c) ? cycles[c] : Cycle(name: "", steps: []) },
            set: { if cycles.indices.contains(c) { cycles[c] = $0 } }
        )
    }

    private func stepBinding(cycle c: Int, step s: Int) -> Binding<Target> {
        func valid() -> Bool { cycles.indices.contains(c) && cycles[c].steps.indices.contains(s) }
        return Binding(
            get: { valid() ? cycles[c].steps[s] : .action(.maximize) },
            set: { if valid() { cycles[c].steps[s] = $0 } }
        )
    }

    private func move(cycle c: Int, step s: Int, by delta: Int) {
        let to = s + delta
        guard cycles.indices.contains(c), cycles[c].steps.indices.contains(s), cycles[c].steps.indices.contains(to) else { return }
        cycles[c].steps.swapAt(s, to)
        focusedStep = StepID(cycle: c, step: to)
    }

    private func addCycle() {
        var n = cycles.count + 1
        while cycles.contains(where: { $0.name == "cycle \(n)" }) { n += 1 }
        cycles.append(Cycle(name: "cycle \(n)", steps: [.action(.maximize)]))
    }
}

/// Per-cycle name editor: lets you backspace freely and commits on submit or focus loss.
private struct CycleNameField: View {
    @Binding var name: String
    let otherNames: Set<String>
    @State private var draft = ""
    @State private var editingName = ""
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $draft)
            .focused($focused)
            .onAppear { draft = name; editingName = name }
            .onChange(of: name) { _, updated in
                if !focused || updated != editingName {
                    draft = updated
                    editingName = updated
                    error = nil
                }
            }
            .onChange(of: draft) { _, _ in error = nil }
            .onSubmit { commit() }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { commit() }
            }
            .onDisappear { commit() }
        if let error { Caption(error) }
    }

    private func commit() {
        guard name == editingName else {
            draft = name
            editingName = name
            error = nil
            return
        }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !otherNames.contains(trimmed) else {
            error = "Use a unique, non-empty name."
            return
        }
        error = nil
        draft = trimmed
        editingName = trimmed
        if trimmed != name { name = trimmed }
    }
}

/// Compact editor for a `Target`: an action, or a 1-based column span (negatives count from the right) and band.
struct TargetEditor: View {
    @Binding var target: Target

    var body: some View {
        HStack {
            Picker("Kind", selection: Binding.choice(target.isAction ? 0 : 1) {
                target = $0 == 0 ? .action(.maximize) : .span(columns: 1...1, band: .full)
            }) {
                Text("Action").tag(0)
                Text("Columns").tag(1)
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel("Target kind")

            switch target {
            case .action(let action):
                Picker("Action", selection: Binding(get: { action }, set: { target = .action($0) })) {
                    ForEach(WindowAction.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Action")
            case .span(let columns, let band):
                ColumnStepper(title: "From", value: Binding(
                    get: { columns.lowerBound },
                    set: { next in
                        let span = (next > 0) != (columns.upperBound > 0)
                            ? next...next : next...max(next, columns.upperBound)
                        target = .span(columns: span, band: band)
                    }
                ))
                ColumnStepper(title: "to", value: Binding(
                    get: { columns.upperBound },
                    set: { next in
                        let span = (next > 0) != (columns.lowerBound > 0)
                            ? next...next : min(columns.lowerBound, next)...next
                        target = .span(columns: span, band: band)
                    }
                ))
                Picker("Band", selection: Binding(get: { band }, set: { target = .span(columns: columns, band: $0) })) {
                    Text("Full").tag(Band.full)
                    Text("Top").tag(Band.top)
                    Text("Bottom").tag(Band.bottom)
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Band")
            }
        }
    }
}

/// Column number stepper that skips 0: 1 … 16 from the left, −1 … −16 from the right.
struct ColumnStepper: View {
    let title: String
    @Binding var value: Int

    var body: some View {
        // Label outside the Stepper: inside a grouped Form a labelled Stepper becomes a full-width
        // label…control row, which pushed step rows wider than the form and clipped them.
        HStack(spacing: 4) {
            Text("\(title) \(value)")
                .monospacedDigit()
                .accessibilityHidden(true)
            Stepper(title) {
                value = value == -1 ? 1 : ColumnChange.delta(1).resolved(from: value, within: -16...16)
            } onDecrement: {
                value = value == 1 ? -1 : ColumnChange.delta(-1).resolved(from: value, within: -16...16)
            }
            .labelsHidden()
            .accessibilityLabel("\(title) column")
            .accessibilityValue(value < 0 ? "\(value.magnitude) from the right" : "\(value)")
        }
        .help("Negative numbers count from the right")
        .fixedSize()
    }
}

/// Which display a command or cycle acts on.
struct DisplaySelectorEditor: View {
    let title: String
    @Binding var selector: DisplaySelector

    /// Connected displays by name, so nobody has to know a display's opaque storage key.
    private var connected: [(name: String, context: DisplayContext)] {
        ScreenNames.connected.filter { !$0.context.id.hasTransientStorageKey }
    }

    private enum Kind: Hashable { case current, cursor, index, id }

    private var kind: Kind {
        switch selector {
        case .current: .current
        case .cursor: .cursor
        case .index: .index
        case .id: .id
        }
    }

    var body: some View {
        LabeledContent(title) {
            HStack {
                Picker(title, selection: Binding.choice(kind) { k in
                    switch k {
                    case .current: selector = .current
                    case .cursor: selector = .cursor
                    case .index: selector = .index(1)
                    case .id:
                        if let first = connected.first { selector = .id(first.context.id.storageKey) }
                    }
                }) {
                    Text("Window’s display").tag(Kind.current)
                    Text("Under the cursor").tag(Kind.cursor)
                    Text("Number (left to right)").tag(Kind.index)
                    Text(connected.isEmpty ? "Specific display (no stable ID)" : "Specific display")
                        .tag(Kind.id).disabled(connected.isEmpty)
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel(title)
                switch selector {
                case .index(let n):
                    Text("\(n)").monospacedDigit().accessibilityHidden(true)
                    Stepper("Display number", value: Binding(get: { n }, set: { selector = .index($0) }), in: 1...16)
                        .labelsHidden()
                        .accessibilityValue("\(n)")
                case .id(let key):
                    let candidates = connected
                    let selected = DisplayResolver.resolve(.id(key), displays: candidates.map(\.context),
                                                           windowFrame: nil, cursor: .zero)
                    Picker("Display", selection: Binding(get: { key }, set: { selector = .id($0) })) {
                        if selected == nil { Text("Not connected").tag(key) }
                        ForEach(candidates, id: \.context.id) { item in
                            Text(item.name).tag(item.context.id == selected?.id ? key : item.context.id.storageKey)
                        }
                    }.labelsHidden().frame(minWidth: 120)
                default:
                    EmptyView()
                }
            }
        }
    }
}

extension Target {
    var isAction: Bool { if case .action = self { true } else { false } }

    var summary: String {
        switch self {
        case .action(let action):
            return action.displayName
        case .span(let columns, let band):
            let cols = columns.lowerBound == columns.upperBound ? "Column \(columns.lowerBound)" : "Columns \(columns.lowerBound)…\(columns.upperBound)"
            return band == .full ? cols : "\(cols), \(band.rawValue)"
        }
    }
}

extension DisplaySelector {
    @MainActor
    var summary: String {
        switch self {
        case .current: return "window’s display"
        case .cursor: return "display under the cursor"
        case .index(let n): return "display \(n)"
        case .id(let key):
            let candidates = ScreenNames.connected
            if let match = DisplayResolver.resolve(.id(key), displays: candidates.map(\.context),
                                                   windowFrame: nil, cursor: .zero),
               let name = candidates.first(where: { $0.context.id == match.id })?.name {
                return name
            }
            return "disconnected display"
        }
    }
}
