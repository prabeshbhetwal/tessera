import AppKit
import SwiftUI

enum SettingsSidebarMetrics {
    static let cornerRadius: CGFloat = 17
    static var surface: RoundedRectangle { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous) }

    static func rowInset(compact: Bool) -> CGFloat { compact ? 6 : 8 }

    static func rowSurface(compact: Bool) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius - rowInset(compact: compact), style: .continuous)
    }
}

/// The Settings navigation is one keyboard stop and scrolls independently of the form.
struct SettingsSidebar: View {
    @Bindable var navigation: SettingsNavigation
    var compact = false
    @FocusState.Binding var focused: Bool
    @State private var hovered: SettingsPane?
    @Namespace private var selectionPlate
    @Environment(\.sidebarRowSize) private var rowSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private static let panes = SettingsGroup.allCases.flatMap(\.panes) + [.about]

    private var titleSize: CGFloat {
        switch rowSize { case .small: 11; case .large: 15; default: 13 }
    }

    private var rowHeight: CGFloat { compact ? 34 : titleSize + 16 }

    var body: some View {
        let rowInset = SettingsSidebarMetrics.rowInset(compact: compact)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 7 : 10) {
                    ForEach(SettingsGroup.allCases, id: \.self) { group in
                        VStack(alignment: .leading, spacing: 2) {
                            if compact {
                                if group != SettingsGroup.allCases.first {
                                    Divider().padding(.horizontal, 8).padding(.bottom, 4)
                                }
                            } else if let title = group.title {
                                Text(title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.bottom, 3)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            ForEach(group.panes, id: \.self) { pane in row(pane).id(pane) }
                        }
                    }
                }
                .padding(.horizontal, rowInset)
                .padding(.top, rowInset)
                .padding(.bottom, 10)
                .animation(compact && !reduceMotion ? SettingsMotion.paneChange(reduceMotion: false) : nil, value: navigation.pane)
                .animation(reduceMotion ? nil : SettingsMotion.quick, value: hovered)
            }
            .scrollBounceBehavior(.basedOnSize)
            .task(id: navigation.pane) {
                let pane = navigation.pane
                // When opening directly to a pane, its row needs to lay out before the first scroll.
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { proxy.scrollTo(pane) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings panes")
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.downArrow) { move(1); return .handled }
    }

    private func row(_ pane: SettingsPane) -> some View {
        let selected = navigation.pane == pane
        let shape = SettingsSidebarMetrics.rowSurface(compact: compact)
        return Button {
            navigation.pane = pane
            focused = true
        } label: {
            HStack(spacing: 8) {
                PaneIcon(pane: pane, size: compact ? 20 : 18)
                if !compact {
                    Text(pane.title)
                        .font(.system(size: titleSize, weight: selected ? .semibold : .regular))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, compact ? 0 : 8)
            .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: compact ? .center : .leading)
            .contentShape(shape)
        }
        .buttonStyle(PressableStyle())
        .background {
            // Press feedback scales the label while the inset plate keeps its corner alignment.
            if selected && compact && !reduceMotion {
                shape.fill(Color.accentColor.opacity(0.15))
                    .matchedGeometryEffect(id: "settings-selection", in: selectionPlate)
            } else if selected {
                shape.fill(Color.accentColor.opacity(0.15))
            } else if hovered == pane {
                shape.fill(.quinary)
            }
        }
        .overlay {
            if selected && focused {
                shape.strokeBorder(Color.accentColor.opacity(contrast == .increased ? 1 : 0.65),
                                   lineWidth: contrast == .increased ? 2 : 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onHover { inside in
            if inside { hovered = pane } else if hovered == pane { hovered = nil }
        }
        .focusable(false)
        .help(pane.title)
        .accessibilityLabel(pane.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func move(_ offset: Int) {
        guard let index = Self.panes.firstIndex(of: navigation.pane) else { return }
        navigation.pane = Self.panes[min(max(index + offset, 0), Self.panes.count - 1)]
    }
}

/// The sidebar's foot, now the title bar holds search instead of a title: Tessera's icon over its name and version,
/// or the icon alone over the icon rail. Opens About.
struct SidebarBrand: View {
    @Bindable var navigation: SettingsNavigation
    let compact: Bool
    var sidebarFocused = false
    @State private var hovered = false
    @Environment(\.colorSchemeContrast) private var contrast

    private static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""

    var body: some View {
        let selected = navigation.pane == .about
        let rowInset = SettingsSidebarMetrics.rowInset(compact: compact)
        let shape = SettingsSidebarMetrics.rowSurface(compact: compact)
        Button { navigation.pane = .about } label: {
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 26, height: 26)
                if !compact {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Tessera").font(.subheadline.weight(.semibold))
                        Text(Self.version).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            .padding(.horizontal, compact ? 0 : 8)
            .padding(.vertical, 6)
            .contentShape(shape)
        }
        .buttonStyle(PressableStyle())
        .background {
            if selected {
                shape.fill(Color.accentColor.opacity(0.15))
            } else if hovered {
                shape.fill(.quinary)
            }
        }
        .overlay {
            if selected && sidebarFocused {
                shape.strokeBorder(Color.accentColor.opacity(contrast == .increased ? 1 : 0.65),
                                   lineWidth: contrast == .increased ? 2 : 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, rowInset)
        .padding(.vertical, rowInset)
        .onHover { hovered = $0 }
        // Not a separate Tab stop: sidebar arrow keys and ⌘0 reach About.
        .focusable(false)
        .help("About Tessera")
        .accessibilityLabel("About Tessera, version \(Self.version)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
