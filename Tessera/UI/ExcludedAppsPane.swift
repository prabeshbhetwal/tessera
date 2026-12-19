import SwiftUI
import TesseraCore
import UniformTypeIdentifiers

struct ExcludedAppsPane: View {
    private enum ListKind { case autoTile, full }

    @Bindable var model: SettingsModel
    @State private var choosing: ListKind?
    @State private var query = ""

    private var hasAny: Bool {
        !model.settings.autoTileExcludedBundleIDs.isEmpty || !model.settings.excludedBundleIDs.isEmpty
    }

    private func filtered(_ list: [String]) -> [String] {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return list }
        return list.filter { Self.name(for: $0).localizedCaseInsensitiveContains(text) }
    }

    private func addable(excluding list: [String]) -> [(bundleID: String, name: String)] {
        Self.runningApps().filter { !list.contains($0.bundleID) }
    }

    var body: some View {
        let autoTileShown = filtered(model.settings.autoTileExcludedBundleIDs)
        let fullShown = filtered(model.settings.excludedBundleIDs)
        Form {
            if hasAny {
                Section {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Filter excluded apps", text: $query)
                            .textFieldStyle(.plain)
                            .labelsHidden()
                    }
                }
            }

            Section {
                appList(autoTileShown, all: model.settings.autoTileExcludedBundleIDs, kind: .autoTile,
                        emptyTitle: "No apps kept untiled",
                        emptyDetail: "Add floating utility or dictation apps to keep them out of automatic tiling and splits.")
                pickerRow(for: .autoTile, existing: model.settings.autoTileExcludedBundleIDs)
                    .settingAnchor("Never auto-tile")
            } header: {
                InfoHeader("Never auto-tile",
                           info: "These apps stay out of automatic tiling, rebalancing and splits. You can still place them yourself with the Ring or shortcuts.")
            }

            Section {
                appList(fullShown, all: model.settings.excludedBundleIDs, kind: .full,
                        emptyTitle: "No completely ignored apps",
                        emptyDetail: "Tessera works in every app. Add one below to turn off the Ring and shortcuts there.")
                pickerRow(for: .full, existing: model.settings.excludedBundleIDs)
                    .settingAnchor("Apps")
            } header: {
                InfoHeader("Ignore completely",
                           info: "While one of these apps is in front, the Ring trigger and your shortcuts do nothing, so the app’s own shortcuts keep working.")
            }

            ResetSection(changes: "Clears both exclusion lists. Never auto-tile has \(model.settings.autoTileExcludedBundleIDs.count) entries and Ignore completely has \(model.settings.excludedBundleIDs.count).") {
                model.settings.autoTileExcludedBundleIDs = []
                model.settings.excludedBundleIDs = []
            }
        }
        .formStyle(.grouped)
        .fileImporter(
            isPresented: Binding(get: { choosing != nil }, set: { if !$0 { choosing = nil } }),
            allowedContentTypes: [.application]
        ) { result in
            guard let kind = choosing else { return }
            choosing = nil
            if case .success(let url) = result, let id = Bundle(url: url)?.bundleIdentifier {
                add(id, to: kind)
            }
        }
        .animation(SettingsMotion.quick, value: autoTileShown)
        .animation(SettingsMotion.quick, value: fullShown)
    }

    @ViewBuilder
    private func appList(_ shown: [String], all: [String], kind: ListKind, emptyTitle: String, emptyDetail: String) -> some View {
        if shown.isEmpty {
            let none = all.isEmpty
            VStack(spacing: 6) {
                Image(systemName: none ? SettingsPane.excludedApps.symbol : "magnifyingglass")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 2)
                Text(none ? emptyTitle : "No apps match \u{201C}\(query)\u{201D}").font(.headline).lineLimit(2)
                Text(none ? emptyDetail : "Try another name.")
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .transition(.opacity)
        }
        ForEach(shown, id: \.self) { bundleID in
            HStack {
                AppIcon(bundleID: bundleID)
                VStack(alignment: .leading) {
                    Text(Self.name(for: bundleID))
                    if model.settings.excludedBundleIDs.contains(bundleID) && model.settings.autoTileExcludedBundleIDs.contains(bundleID) {
                        Caption("In both lists. Ignore completely takes priority.")
                    }
                }
                Spacer()
                Button {
                    remove(bundleID, from: kind)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove \(Self.name(for: bundleID)) from \(kind == .autoTile ? "Never auto-tile" : "Ignore completely")")
                .help(kind == .autoTile ? "Remove from Never auto-tile" : "Remove from Ignore completely")
            }
        }
    }

    private func pickerRow(for kind: ListKind, existing: [String]) -> some View {
        let options = addable(excluding: existing)
        return HStack {
            Menu("Add Running App") {
                ForEach(options, id: \.bundleID) { app in
                    Button(app.name) { add(app.bundleID, to: kind) }
                }
            }
            .disabled(options.isEmpty)
            .fixedSize()
            Button("Choose App…") { choosing = kind }
            Spacer()
        }
    }

    private func add(_ bundleID: String, to kind: ListKind) {
        switch kind {
        case .autoTile:
            guard !model.settings.autoTileExcludedBundleIDs.contains(bundleID) else { return }
            model.settings.autoTileExcludedBundleIDs.append(bundleID)
        case .full:
            guard !model.settings.excludedBundleIDs.contains(bundleID) else { return }
            model.settings.excludedBundleIDs.append(bundleID)
        }
    }

    private func remove(_ bundleID: String, from kind: ListKind) {
        switch kind {
        case .autoTile: model.settings.autoTileExcludedBundleIDs.removeAll { $0 == bundleID }
        case .full: model.settings.excludedBundleIDs.removeAll { $0 == bundleID }
        }
    }

    static func name(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        // Finder's display name keeps ".app" when the user shows extensions; the app's name doesn't include it.
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    static func runningApps() -> [(bundleID: String, name: String)] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap { app in app.bundleIdentifier.map { ($0, app.localizedName ?? $0) } }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

private struct AppIcon: View {
    let bundleID: String

    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "app.dashed")
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
        }
    }
}

#Preview {
    ExcludedAppsPane(model: SettingsModel())
}
