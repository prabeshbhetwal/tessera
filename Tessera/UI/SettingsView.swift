import AppKit
import Observation
import SwiftUI
import TesseraCore

/// The Settings window's independent navigation, form and live preview.
struct SettingsView: View {
    /// Fixed window size in content points (smaller only on a screen that can't fit it).
    static let width: CGFloat = 1_100
    static let height: CGFloat = 740

    @Bindable var model: SettingsModel
    @Bindable var navigation: SettingsNavigation
    var displays: [DisplayContext]

    @Environment(\.sidebarRowSize) private var rowSize
    @Environment(\.colorScheme) private var colourScheme
    @State private var dragStart: CGFloat?
    @State private var previewExpanded = true
    @State private var showsExpandedDemo = false
    @FocusState private var sidebarFocused: Bool

    /// Fit the longest name at the user's system sidebar text size, including icons and row insets.
    private var fittedWidth: CGFloat {
        let size: CGFloat = switch rowSize { case .small: 11; case .large: 15; default: 13 }
        let font = NSFont.systemFont(ofSize: size, weight: .semibold)
        let longest = SettingsGroup.allCases.flatMap(\.panes).map { ($0.title as NSString).size(withAttributes: [.font: font]).width }
        return ceil(longest.max() ?? 0) + 60
    }

    /// The search field's text. Typing opens the results under the field; clearing it closes them.
    private var query: Binding<String> {
        Binding(get: { navigation.query }, set: { text in
            navigation.query = text
            navigation.resultsOpen = navigation.isSearching
        })
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = SettingsLayout(size: geometry.size, fittedSidebar: fittedWidth,
                                        prefersCompact: navigation.compactSidebar, rememberedSidebar: navigation.sidebarWidth,
                                        hasLivePreview: navigation.pane.hasLivePreview, previewVisible: previewExpanded)
            shell(layout)
                .toolbar {
                    ToolbarItem(placement: .navigation) { sidebarButton(forcedCompact: layout.forcesCompactSidebar) }
                    if navigation.pane.hasLivePreview && !layout.showsPreviewDrawer {
                        ToolbarItem(placement: .primaryAction) {
                            Button {
                                previewExpanded.toggle()
                            } label: {
                                Label(previewExpanded ? "Hide Live Preview" : "Show Live Preview", systemImage: "sidebar.right")
                            }
                            .help(previewExpanded ? "Hide Live Preview" : "Show Live Preview")
                            .keyboardShortcut("p", modifiers: [.command, .option])
                        }
                    }
                    ToolbarItem(placement: .principal) {
                        searchField(width: min(SearchResultsPanel.fieldWidth, max(90, geometry.size.width - 218)))
                    }
                }
        }
        .sheet(isPresented: $showsExpandedDemo) { SettingsExpandedDemo(model: model, navigation: navigation, displays: displays) }
        .disabled(model.isReplacingSettings)
        .onChange(of: model.settings) { old, new in navigation.inspectChange(from: old, to: new) }
        .animation(SettingsMotion.dropAnimation(reduceMotion: reduceMotion), value: navigation.showsResults)
        .background {
            ForEach(SettingsPane.allCases, id: \.self) { pane in
                if let key = pane.shortcutKey {
                    KeyCommand(KeyEquivalent(key)) { navigation.pane = pane }
                }
            }
            KeyCommand("f") { navigation.focusSearch() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func shell(_ layout: SettingsLayout) -> some View {
        VStack(spacing: 8) {
            if let error = model.saveError {
                HStack {
                    Label(error, systemImage: "exclamationmark.triangle")
                    Spacer(minLength: 6)
                    if let retry = model.retrySave { Button("Retry", action: retry) }
                }
                .font(.callout)
                .padding(10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityElement(children: .contain)
            }
            HStack(spacing: layout.gap) {
                sidebar(compact: layout.compactSidebar, width: layout.sidebarWidth,
                        resizable: !layout.forcesCompactSidebar)
                VStack(spacing: layout.gap) {
                    pane(width: layout.paneWidth)
                    if layout.showsPreviewDrawer { previewDrawer(layout) }
                }
                .frame(width: layout.paneWidth)
                if layout.previewDocked {
                    panel(ScrollView {
                        SettingsInspector(model: model, navigation: navigation, context: .docked, displays: displays,
                                          playbackEnabled: !showsExpandedDemo, showDemo: { showsExpandedDemo = true })
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .id(navigation.pane)
                    .frame(width: layout.previewWidth)
                    .frame(maxHeight: .infinity))
                    .accessibilityIdentifier("settings-live-preview")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(layout.inset)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay { if navigation.showsResults { dismissResults } }
        .overlay(alignment: .top) {
            if navigation.showsResults {
                SearchResultsPanel(model: model, navigation: navigation,
                                   availableWidth: max(1, layout.size.width - layout.inset * 2),
                                   availableHeight: max(1, layout.size.height - layout.inset * 2))
                    .padding(.top, 5)
                    .transition(SettingsMotion.drop(reduceMotion: reduceMotion))
            }
        }
        .environment(\.settingsInspector, navigation)
    }

    private func previewDrawer(_ layout: SettingsLayout) -> some View {
        panel(VStack(spacing: 0) {
            Button {
                withAnimation(glide) { previewExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Label("Live Preview", systemImage: "sidebar.right")
                        .font(.callout.weight(.semibold))
                    Spacer()
                    Image(systemName: previewExpanded ? "chevron.down" : "chevron.up")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .frame(height: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("p", modifiers: [.command, .option])
            .accessibilityValue(previewExpanded ? "Expanded" : "Collapsed")
            .help(previewExpanded ? "Hide the live preview" : "Show the live preview")
            if previewExpanded {
                Divider()
                ScrollView {
                    SettingsInspector(model: model, navigation: navigation, context: .drawer, displays: displays,
                                      playbackEnabled: !showsExpandedDemo, showDemo: { showsExpandedDemo = true })
                }
                .scrollBounceBehavior(.basedOnSize)
                .id(navigation.pane)
                .frame(height: layout.drawerHeight)
                .transition(.opacity)
            }
        }
        .frame(width: layout.paneWidth))
        .accessibilityIdentifier("settings-preview-drawer")
    }

    private func panel<Content: View>(_ content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 17)
        return content
            .background(Color(nsColor: .controlBackgroundColor), in: shape)
            .clipShape(shape)
            .overlay { shape.strokeBorder(.primary.opacity(0.09)).allowsHitTesting(false) }
            .shadow(color: .black.opacity(colourScheme == .dark ? 0.22 : 0.045), radius: 8, y: 3)
    }

    private func searchField(width: CGFloat) -> some View {
        SearchField(text: query, focusRequests: navigation.searchFocusRequests,
                    onKey: navigation.pressSearchKey, onFocus: navigation.reopenResults,
                    onDismiss: { navigation.resultsOpen = false })
            .frame(width: width)
            .overlay(alignment: .trailing) {
                if navigation.query.isEmpty, width >= 160 {
                    MiniKeycap("⌘F")
                        .padding(.trailing, 7)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    private func sidebarButton(forcedCompact: Bool) -> some View {
        let title = forcedCompact ? "Sidebar uses icons in small windows"
            : navigation.compactSidebar ? "Show pane names" : "Show icons only"
        return Button { toggleSidebar() } label: { Label("Sidebar", systemImage: "sidebar.left") }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .disabled(forcedCompact)
            .help(title)
            .accessibilityLabel(title)
    }

    private func sidebar(compact: Bool, width: CGFloat, resizable: Bool) -> some View {
        let shape = SettingsSidebarMetrics.surface
        return VStack(spacing: 0) {
            SettingsSidebar(navigation: navigation, compact: compact, focused: $sidebarFocused)
                .frame(maxHeight: .infinity, alignment: .top)
            Divider().padding(.horizontal, compact ? 10 : 12)
            SidebarBrand(navigation: navigation, compact: compact, sidebarFocused: sidebarFocused)
        }
        .frame(width: width, alignment: .leading)
        .background(.regularMaterial, in: shape)
        .clipShape(shape)
        .contentShape(shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.09)).allowsHitTesting(false) }
        .shadow(color: .black.opacity(colourScheme == .dark ? 0.21 : 0.065), radius: 7, y: 3)
        .overlay(alignment: .trailing) {
            if resizable { resizeHandle(from: width).offset(x: 3) }
        }
    }

    /// Dragging the sidebar edge also switches between names and icons.
    private func resizeHandle(from width: CGFloat) -> some View {
        Color.clear
            .frame(width: 6)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let start = dragStart ?? width
                    dragStart = start
                    let proposed = start + drag.translation.width
                    let fitted = fittedWidth
                    let clamped = min(max(proposed, fitted), SettingsLayout.maxSidebarWidth)
                    let icons = proposed < (SettingsRail.width + fitted) / 2
                    if icons != navigation.compactSidebar { withAnimation(glide) { navigation.compactSidebar = icons } }
                    if !icons { navigation.sidebarWidth = clamped }
                }
                .onEnded { _ in dragStart = nil })
            .accessibilityHidden(true)
    }

    /// The pane's header over its form, scrolled to a search result's row when one is revealed.
    private func pane(width: CGFloat) -> some View {
        panel(ScrollViewReader { proxy in
            ZStack {
                VStack(spacing: 0) {
                    if navigation.pane != .about { PaneHeader(pane: navigation.pane) }
                    paneView.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .id(navigation.pane)
                .transition(SettingsMotion.arrival(reduceMotion: reduceMotion))
            }
            .animation(SettingsMotion.paneChange(reduceMotion: reduceMotion), value: navigation.pane)
            .scrollContentBackground(.hidden)
            .environment(\.settingsPaneKey, navigation.pane.key)
            .environment(\.settingsHighlight, navigation.highlight)
            .task(id: navigation.reveals) { await scrollToHighlight(proxy) }
        }
        .frame(minHeight: 0, idealHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .frame(width: width, alignment: .leading))
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The sidebar's glide between names and icons. Instant with Reduce Motion.
    private var glide: Animation? { reduceMotion ? nil : SettingsMotion.glide }

    /// Behind the open results: a click anywhere else in the window folds them away, keeping the search text.
    private var dismissResults: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { navigation.closeResults() }
            .accessibilityHidden(true)
    }

    private func presentShortcutDemo(_ id: String) {
        navigation.hotkeyID = id
        showsExpandedDemo = true
    }

    private func toggleSidebar() {
        withAnimation(glide) { navigation.compactSidebar.toggle() }
    }

    /// After a search reveal: let the new pane lay out, bring the row to the middle, then fade the highlight.
    private func scrollToHighlight(_ proxy: ScrollViewProxy) async {
        guard let id = navigation.highlight else { return }
        // Twice: a pane that takes longer to lay out than the first wait misses the first scroll.
        for wait in [80, 250] {
            try? await Task.sleep(for: .milliseconds(wait))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { proxy.scrollTo(id, anchor: .center) }
        }
        try? await Task.sleep(for: .seconds(2.5))
        guard !Task.isCancelled, navigation.highlight == id else { return }
        navigation.highlight = nil
    }

    @ViewBuilder private var paneView: some View {
        switch navigation.pane {
        case .general: GeneralPane(model: model)
        case .updates: UpdatesPane(model: model)
        case .excludedApps: ExcludedAppsPane(model: model)
        case .shortcuts: ShortcutsPane(model: model, navigation: navigation, showLayoutDemo: presentShortcutDemo)
        case .cycles: CyclesPane(model: model, showPreview: { withAnimation(glide) { previewExpanded = true } })
        case .splits: SplitsPane(model: model, displays: displays)
        case .displays: DisplaysPane(model: model, displays: displays)
        case .ring: RingPane(model: model)
        case .overlay: OverlayPane(model: model)
        case .preview: PreviewPane(model: model)
        case .motion: MotionPane(model: model)
        case .automation: AutomationPane(model: model)
        case .about: AboutPane()
        }
    }
}

#Preview {
    SettingsView(model: SettingsModel(), navigation: SettingsNavigation(), displays: [])
}
