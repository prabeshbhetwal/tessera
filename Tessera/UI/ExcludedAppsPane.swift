import SwiftUI
import TesseraCore
import UniformTypeIdentifiers

/// SwiftUI closes the file picker (`isPresented` becomes false) before it hands over the choice, so the list
/// being added to is remembered apart from whether the picker is showing.
struct ExcludedAppPicker {
    enum ListKind { case autoTile, full }

    var isPresented = false
    private(set) var list = ListKind.autoTile

    mutating func choose(for list: ListKind) {
        self.list = list
        isPresented = true
    }

    func finish(_ result: Result<URL, any Error>, settings: inout TesseraSettings) {
        guard case .success(let url) = result, let id = Bundle(url: url)?.bundleIdentifier else { return }
        Self.add(id, to: list, settings: &settings)
    }

    static func add(_ bundleID: String, to list: ListKind, settings: inout TesseraSettings) {
        let path: WritableKeyPath<TesseraSettings, [String]> = switch list {
        case .autoTile: \.autoTileExcludedBundleIDs
        case .full: \.excludedBundleIDs
        }
        guard !settings[keyPath: path].contains(bundleID) else { return }
        settings[keyPath: path].append(bundleID)
    }
}

struct ExcludedAppsPane: View {
    private typealias ListKind = ExcludedAppPicker.ListKind

    @Bindable var model: SettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var picker = ExcludedAppPicker()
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
        .fileImporter(isPresented: $picker.isPresented, allowedContentTypes: [.application]) { result in
            picker.finish(result, settings: &model.settings)
        }
        .animation(reduceMotion ? nil : SettingsMotion.quick, value: autoTileShown)
        .animation(reduceMotion ? nil : SettingsMotion.quick, value: fullShown)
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
                CachedAppIcon(bundleID: bundleID)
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
            Button("Choose App…") { picker.choose(for: kind) }
            Spacer()
        }
    }

    private func add(_ bundleID: String, to kind: ListKind) {
        ExcludedAppPicker.add(bundleID, to: kind, settings: &model.settings)
    }

    private func remove(_ bundleID: String, from kind: ListKind) {
        switch kind {
        case .autoTile: model.settings.autoTileExcludedBundleIDs.removeAll { $0 == bundleID }
        case .full: model.settings.excludedBundleIDs.removeAll { $0 == bundleID }
        }
    }

    static func name(for bundleID: String) -> String { AppInfoCache.name(for: bundleID) }

    static func runningApps() -> [(bundleID: String, name: String)] {
        _ = AppInfoCache.revision
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap { app -> (bundleID: String, name: String)? in
                guard let id = app.bundleIdentifier, seen.insert(id).inserted else { return nil }
                return (id, app.localizedName ?? id)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

#Preview {
    ExcludedAppsPane(model: SettingsModel())
}
