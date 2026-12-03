import SwiftUI
import TesseraCore

/// Settings for groups placed by the tiling commands and automatic window joins.
struct DisplayGroupLayoutControls: View {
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

    var body: some View {
        Picker("Group tiling layout", selection: binding(\.preference, anchor: "Group tiling layout")) {
            Text("Automatic").tag(GroupLayoutPreference.automatic)
            Text(portrait ? "Top to bottom" : "Side by side").tag(GroupLayoutPreference.sideBySide)
            Text("Prefer a grid").tag(GroupLayoutPreference.preferGrid)
        }
        .settingAnchor(tagged ? "Group tiling layout" : nil)
        .onHover { over in if over { inspect("Group tiling layout") } }
        .accessibilityHint("Applies to tiling a group of windows and making room for a new window.")

        DisclosureGroup("Advanced group tiling", isExpanded: $advanced) {
            SliderRow(title: "Minimum tile width", value: binding(\.minimumTileWidth, anchor: "Minimum tile width"),
                      range: GroupLayoutSettings.tileWidthRange, step: 8, anchor: tagged ? "Minimum tile width" : nil)
                .onHover { over in if over { inspect("Minimum tile width") } }
            SliderRow(title: "Minimum tile height", value: binding(\.minimumTileHeight, anchor: "Minimum tile height"),
                      range: GroupLayoutSettings.tileHeightRange, step: 8, anchor: tagged ? "Minimum tile height" : nil)
                .onHover { over in if over { inspect("Minimum tile height") } }
            StepperRow(title: "Maximum tiling columns", value: binding(\.maximumColumns, anchor: "Maximum tiling columns"),
                       range: GroupLayoutSettings.columnsRange, anchor: tagged ? "Maximum tiling columns" : nil)
                .onHover { over in if over { inspect("Maximum tiling columns") } }
            StepperRow(title: "Maximum tiling rows", value: binding(\.maximumRows, anchor: "Maximum tiling rows"),
                       range: GroupLayoutSettings.rowsRange, anchor: tagged ? "Maximum tiling rows" : nil)
                .onHover { over in if over { inspect("Maximum tiling rows") } }
            Picker("Full-height tile side", selection: binding(\.fullHeightSide, anchor: "Full-height tile side")) {
                Text("Automatic").tag(GroupLayoutSide.automatic)
                Text("Left").tag(GroupLayoutSide.left)
                Text("Right").tag(GroupLayoutSide.right)
            }
            .settingAnchor(tagged ? "Full-height tile side" : nil)
            .onHover { over in if over { inspect("Full-height tile side") } }
            .accessibilityHint("Applies when the layout places a full-height tile beside other windows.")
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
