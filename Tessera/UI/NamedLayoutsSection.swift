import SwiftUI
import TesseraCore

/// Settings › Splits › Named layouts: apply, rename, update or delete each one, and save a new one.
struct NamedLayoutsSection: View {
    let model: SettingsModel
    let displays: [DisplayContext]
    @Environment(\.settingsInspector) private var navigation
    @State private var naming: LayoutNaming?
    @State private var updating: NamedLayout?
    @State private var deleting: NamedLayout?
    /// What the last command here did. The other panes' messages come from a menu or key; this one was a click here.
    @State private var result: String?

    static let info = "A named layout remembers where your windows are, such as for writing or meetings. Applying one moves "
        + "the windows that are open and leaves everything else alone. It stores each window’s app, display and position, "
        + "never its title."

    var body: some View {
        Section {
            ForEach(model.settings.namedLayouts) { layout in row(layout) }
            HStack {
                Spacer()
                Button("Save Current Arrangement…") { naming = LayoutNaming(layout: nil) }
                    .disabled(model.settings.namedLayouts.count >= NamedLayout.capacity)
                    .settingAnchor("Save Current Arrangement…")
            }
        } header: {
            InfoHeader("Named layouts", info: Self.info).settingAnchor("Named layouts")
        } footer: {
            if let result {
                Footer(result)
            } else if model.settings.namedLayouts.isEmpty {
                Footer("No layouts yet. Put your windows where you want them, then save the arrangement.")
            }
        }
        .sheet(item: $naming) { naming in
            LayoutNameSheet(naming: naming, problem: { model.settings.layoutNameProblem($0, renaming: naming.layout?.id) }) { name in
                if let layout = naming.layout { model.settings.renameLayout(layout.id, to: name) }
                else { run(.saveLayout(name: name, replacing: false)) }
            }
        }
        .confirmationDialog("Update “\(updating?.name ?? "")” to the current arrangement?", isPresented: presence($updating),
                            titleVisibility: .visible, presenting: updating) { layout in
            Button("Update") { run(.saveLayout(name: layout.name, replacing: true)) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Where your windows are now replaces what this layout remembers.")
        }
        .confirmationDialog("Delete the layout “\(deleting?.name ?? "")”?", isPresented: presence($deleting),
                            titleVisibility: .visible, presenting: deleting) { layout in
            Button("Delete Layout", role: .destructive) {
                result = nil
                model.settings.deleteLayout(layout.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: { layout in
            Text(model.settings.layoutBindings(layout.id).isEmpty ? "Your windows stay where they are."
                : "Its shortcut is removed too. Your windows stay where they are.")
        }
    }

    private func row(_ layout: NamedLayout) -> some View {
        HStack(spacing: 10) {
            AppIconStack(bundleIDs: layout.places.map(\.bundleID))
            VStack(alignment: .leading, spacing: 2) {
                Text(layout.name).lineLimit(1).truncationMode(.tail).help(layout.name)
                Caption(detail(layout))
            }
            Spacer(minLength: 8)
            Button("Apply") { run(.applyLayout(name: layout.name)) }
                .accessibilityLabel("Apply \(layout.name)")
            Menu {
                Button("Rename…") { naming = LayoutNaming(layout: layout) }
                Button("Update to Current Arrangement…") { updating = layout }
                Button(shortcut(layout) == nil ? "Set Shortcut…" : "Edit Shortcut…") {
                    navigation?.revealShortcut(for: .applyLayout(name: layout.name), named: layout.name, model: model)
                }
                Divider()
                Button("Delete…", role: .destructive) { deleting = layout }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Rename, update or delete this layout, or set its shortcut")
            .accessibilityLabel("More for \(layout.name)")
        }
    }

    /// "4 windows · ⌃⌥1 · 1 on a display that isn’t connected"
    private func detail(_ layout: NamedLayout) -> String {
        let away = layout.places.count {
            DisplayResolver.resolve(.id($0.display), displays: displays, windowFrame: nil, cursor: .zero) == nil
        }
        let missing = away == 0 || displays.isEmpty ? nil : "\(away) on a display that isn’t connected"
        return [layout.windowCount, shortcut(layout), missing].compactMap { $0 }.joined(separator: " · ")
    }

    private func shortcut(_ layout: NamedLayout) -> String? {
        let status = CycleShortcutStatus.selection(for: .applyLayout(name: layout.name), in: model.settings).status
        if case .assigned(let key) = status { return key.displayString }
        return status == .unassigned ? nil : status.description
    }

    private func run(_ command: Command) {
        Task { result = await CommandBridge.reportToSettings(command) }
    }

    private func presence(_ item: Binding<NamedLayout?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

/// The layout being renamed, or nil for a new one.
struct LayoutNaming: Identifiable {
    let layout: NamedLayout?
    var id: String { layout?.id ?? "" }
}

/// Asks for a layout's name and says at once why one can't be used.
struct LayoutNameSheet: View {
    let naming: LayoutNaming
    let problem: (String) -> String?
    let save: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        let problem = problem(name)
        VStack(alignment: .leading, spacing: 12) {
            Text(naming.layout.map { "Rename “\($0.name)”" } ?? "Save Current Arrangement").font(.headline)
            TextField("Name", text: $name, prompt: Text("Writing, Coding, Meeting…"))
                .textFieldStyle(.roundedBorder)
            // Always there, so the sheet doesn't change height as someone types.
            Caption(name.isEmpty ? "Saves where your open windows are now." : problem ?? " ")
                .opacity(name.isEmpty && naming.layout != nil ? 0 : 1)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(naming.layout == nil ? "Save" : "Rename") {
                    dismiss()
                    save(name)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { name = naming.layout?.name ?? "" }
    }
}

extension CommandBridge {
    /// Runs a command for a button in Settings and returns what to show beside it. VoiceOver hears it too.
    static func reportToSettings(_ command: Command) async -> String? {
        let result = await execute(command, source: .menu)
        guard result.superseded != true else { return nil }
        let message = result.message ?? (result.ok ? command.summary : "Command failed")
        AccessibilityNotification.Announcement(message).post()
        return message
    }
}
