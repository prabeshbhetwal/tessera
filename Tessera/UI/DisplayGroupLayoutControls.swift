import SwiftUI
import TesseraCore

/// Settings for groups placed by the tiling commands and automatic window joins.
struct DisplayGroupLayoutControls: View {
    let display: DisplayContext
    @Binding var layout: GroupLayoutSettings
    let portrait: Bool
    let tagged: Bool
    let inspect: (String) -> Void

    @Environment(\.settingsHighlight) private var highlight
    @State private var advanced = false

    private static let advancedAnchors: Set<String> = [
        "Minimum tile width", "Minimum tile height", "Maximum tiling columns", "Maximum tiling rows", "Full-height tile side",
    ]

    static func previews(_ anchor: String) -> Bool {
        anchor == "Group tiling layout" || advancedAnchors.contains(anchor)
    }

    private var limits: DisplayTilingLimits {
        GroupTiling.limits(on: display, layout: layout)
    }

    private var clampedColumns: Binding<Int> {
        let cap = limits.maxColumns
        return Binding(
            get: { min(layout.maximumColumns, cap) },
            set: { newValue in
                let bounded = min(max(newValue, 1), cap)
                guard layout.maximumColumns != bounded else { return }
                inspect("Maximum tiling columns")
                layout.maximumColumns = bounded
            }
        )
    }

    private var clampedRows: Binding<Int> {
        let cap = limits.maxRows
        return Binding(
            get: { min(layout.maximumRows, cap) },
            set: { newValue in
                let bounded = min(max(newValue, 1), cap)
                guard layout.maximumRows != bounded else { return }
                inspect("Maximum tiling rows")
                layout.maximumRows = bounded
            }
        )
    }

    var body: some View {
        let limits = self.limits
        Picker("Group tiling layout", selection: binding(\.preference, anchor: "Group tiling layout")) {
            Text("Automatic").tag(GroupLayoutPreference.automatic)
            Text(portrait ? "Top to bottom" : "Side by side").tag(GroupLayoutPreference.sideBySide)
            Text("Prefer a grid").tag(GroupLayoutPreference.preferGrid)
        }
        .settingAnchor(tagged ? "Group tiling layout" : nil)
        .onHover { over in if over { inspect("Group tiling layout") } }
        .accessibilityHint("Applies to tiling a group of windows and making room for a new window.")

        Caption(limits.summary(preference: layout.preference))

        DisclosureGroup("Advanced group tiling", isExpanded: $advanced) {
            SliderRow(title: "Minimum tile width", value: binding(\.minimumTileWidth, anchor: "Minimum tile width"),
                      range: GroupLayoutSettings.tileWidthRange, step: 8, anchor: tagged ? "Minimum tile width" : nil)
                .onHover { over in if over { inspect("Minimum tile width") } }
            SliderRow(title: "Minimum tile height", value: binding(\.minimumTileHeight, anchor: "Minimum tile height"),
                      range: GroupLayoutSettings.tileHeightRange, step: 8, anchor: tagged ? "Minimum tile height" : nil)
                .onHover { over in if over { inspect("Minimum tile height") } }
            StepperRow(title: "Maximum tiling columns", value: clampedColumns,
                       range: 1...limits.maxColumns, anchor: tagged ? "Maximum tiling columns" : nil)
                .disabled(limits.maxColumns <= 1)
                .onHover { over in if over { inspect("Maximum tiling columns") } }
            StepperRow(title: "Maximum tiling rows", value: clampedRows,
                       range: 1...limits.maxRows, anchor: tagged ? "Maximum tiling rows" : nil)
                .disabled(limits.maxRows <= 1)
                .onHover { over in if over { inspect("Maximum tiling rows") } }
            Caption("This display fits up to \(limits.maxColumns) column\(limits.maxColumns == 1 ? "" : "s") × \(limits.maxRows) row\(limits.maxRows == 1 ? "" : "s") at this minimum tile size.")
                .frame(maxWidth: .infinity, alignment: .leading)
            Picker("Full-height tile side", selection: binding(\.fullHeightSide, anchor: "Full-height tile side")) {
                Text("Automatic").tag(GroupLayoutSide.automatic)
                Text("Left").tag(GroupLayoutSide.left)
                Text("Right").tag(GroupLayoutSide.right)
            }
            .settingAnchor(tagged ? "Full-height tile side" : nil)
            .onHover { over in if over { inspect("Full-height tile side") } }
            .accessibilityHint("Applies when the layout places a full-height tile beside stacked windows.")
            if layout != .defaults {
                Button("Restore Group Defaults") {
                    inspect("Group tiling layout")
                    layout = .defaults
                }
            }
        }
        .onChange(of: highlight, initial: true) { _, id in
            if tagged, let id, Self.advancedAnchors.contains(where: { id == "displays/\($0)" }) { advanced = true }
        }
    }

    private func binding<Value: Equatable>(_ keyPath: WritableKeyPath<GroupLayoutSettings, Value>, anchor: String) -> Binding<Value> {
        Binding(
            get: { layout[keyPath: keyPath] },
            set: { newValue in
                guard layout[keyPath: keyPath] != newValue else { return }
                inspect(anchor)
                layout[keyPath: keyPath] = newValue
            }
        )
    }
}
