import TesseraCore

/// Keyboard edits and VoiceOver actions can change a control without moving the pointer.
@MainActor
extension SettingsNavigation {
    func inspectChange(from old: TesseraSettings, to new: TesseraSettings) {
        guard pane.hasLivePreview else { return }
        if pane == .cycles, old.cycles != new.cycles {
            let name = new.cycles.first { !old.cycles.contains($0) }?.name ?? new.cycles.first?.name
            if cycleName != name { cycleName = name }
            if inspectedEntry != nil { inspectedEntry = nil }
            return
        }
        if pane == .displays, old.displayOverrides != new.displayOverrides {
            // The row explicitly selects its example for Use Automatic. A bulk reset can
            // remove many profiles and should leave the inspector on the current topic.
            if let modified = new.displayOverrides.keys.sorted().first(where: { old.displayOverrides[$0] != new.displayOverrides[$0] }) {
                if displayKey != modified { displayKey = modified }
                let previousGroup = old.displayOverrides[modified]?.groupLayout ?? .defaults
                let currentGroup = new.displayOverrides[modified]?.groupLayout ?? .defaults
                if previousGroup != currentGroup {
                    inspect(Self.groupLayoutAnchor(from: previousGroup, to: currentGroup), in: "displays")
                } else if let previous = old.displayOverrides[modified], let current = new.displayOverrides[modified] {
                    if previous.columns != current.columns { inspect("Columns", in: "displays") }
                    else if previous.gap != current.gap { inspect("Gap", in: "displays") }
                    else if previous.padding != current.padding { inspect("Padding", in: "displays") }
                }
            }
            return
        }
        let entries = SettingsCatalog.entries.filter { $0.pane == pane.key }
        let matches = entries.filter { entry in
            guard let anchor = entry.anchor, pane.previews(anchor) else { return false }
            if let toggle = SearchQuickToggles.switch(for: entry) {
                return old[keyPath: toggle.path] != new[keyPath: toggle.path]
            }
            return Self.valueChanges[entry.id]?(old, new) == true
        }
        // Keep an explicitly chosen composite action or preset when it changed multiple values.
        // Observation reports same-value writes too, and a slider drag lands here on every tick.
        if matches.count == 1 {
            if inspectedEntry != matches[0] { inspectedEntry = matches[0] }
        } else if matches.count > 1,
                  !matches.contains(where: { $0.id == inspectedEntry?.id }) {
            // Editing a built-in colour also forks its theme. Show the edited colour in that case.
            inspectedEntry = pane == .overlay && old.customThemes != new.customThemes
                ? matches.first(where: { $0.section.contains("colours") }) ?? matches[0] : matches[0]
        }
    }

    private static func groupLayoutAnchor(from old: GroupLayoutSettings, to new: GroupLayoutSettings) -> String {
        let changes = [
            old.preference != new.preference ? "Group tiling layout" : nil,
            old.minimumTileWidth != new.minimumTileWidth ? "Minimum tile width" : nil,
            old.minimumTileHeight != new.minimumTileHeight ? "Minimum tile height" : nil,
            old.maximumColumns != new.maximumColumns ? "Maximum tiling columns" : nil,
            old.maximumRows != new.maximumRows ? "Maximum tiling rows" : nil,
            old.fullHeightSide != new.fullHeightSide ? "Full-height tile side" : nil,
        ].compactMap { $0 }
        return changes.count == 1 ? changes[0] : "Group tiling layout"
    }

    private static func changed<T: Equatable>(_ path: KeyPath<TesseraSettings, T>) -> (TesseraSettings, TesseraSettings) -> Bool {
        { $0[keyPath: path] != $1[keyPath: path] }
    }

    private static let valueChanges: [String: (TesseraSettings, TesseraSettings) -> Bool] = [
        "displays/New displays gap": changed(\.defaultGap), "displays/New displays padding": changed(\.defaultPadding),
        "displays/Minimum column width": changed(\.sizing.minColumnWidth),
        "displays/Ideal column width": changed(\.sizing.idealColumnWidth),
        "displays/Maximum column width": changed(\.sizing.maxColumnWidth),
        "displays/Minimum portrait row height": changed(\.sizing.minRowHeight),
        "displays/Column limit": changed(\.sizing.maxColumns),
        "splits/When a window is minimised": changed(\.splitOnMinimise),
        "splits/When a window closes but its app keeps running": changed(\.splitOnCloseKeepsRunning),
        "splits/When a corner window closes": changed(\.splitCornerCloseAction),
        "splits/Rebalance on": changed(\.splitSnapRebalanceScope),
        "splits/Make room on": changed(\.splitNewWindowScope), "splits/Wait before tiling a new app": changed(\.splitNewWindowWait),
        "splits/When a new window won’t fit in a row": changed(\.splitJoinOverflowAction),
        "splits/Restore last order": changed(\.splitRestoresOrder),
        "splits/Empty space when order changes": changed(\.splitGapPlacement), "splits/Learned splits": changed(\.learnedSplits),
        "splits/Named layouts": changed(\.namedLayouts),
        "ring/Chord": changed(\.trigger), "ring/Directions": changed(\.ring.wedges),
        "ring/Radius": changed(\.ring.radius), "ring/Thickness": changed(\.ring.thickness),
        "ring/Point threshold": changed(\.ring.flickDistance),
        "ring/Top band": changed(\.ring.topBand), "ring/Bottom band": changed(\.ring.bottomBand),
        "overlay/Appearance": changed(\.appearance), "overlay/Theme": changed(\.themeName),
        "overlay/Show the hint again": changed(\.ring.pointingHintsSeen), "overlay/Layout icons": changed(\.ring.iconStyle),
        "overlay/Ring": changed(\.selectedTheme.ring.fillHex), "overlay/Ring tint": changed(\.selectedTheme.ring.opacity),
        "overlay/Lines and icons": changed(\.selectedTheme.ring.strokeHex), "overlay/Selected layout": changed(\.selectedTheme.accentHex),
        "overlay/Grid": changed(\.selectedTheme.ring.gridHex), "overlay/Snap preview": changed(\.selectedTheme.previewHex),
        "overlay/Label": changed(\.selectedTheme.labelHex), "overlay/Label text": changed(\.selectedTheme.labelTextHex),
        "overlay/Outline of the current frame": changed(\.selectedTheme.outlineHex), "overlay/Dimming": changed(\.selectedTheme.dimHex),
        "preview/Fill the preview with": changed(\.preview.style), "preview/Fill opacity": changed(\.preview.opacity),
        "preview/Border width": changed(\.preview.borderWidth),
        "preview/Match the window's corner radius": changed(\.preview.useWindowCornerRadius),
        "preview/Corner radius": changed(\.preview.cornerRadius), "preview/Show a label on the preview": changed(\.preview.showLabel),
        "preview/Size in points": changed(\.preview.labelShowsSize), "preview/Slot name": changed(\.preview.labelShowsSlot),
        "preview/Position": changed(\.preview.labelPosition), "preview/Dim the windows the preview covers": changed(\.preview.showNeighbours),
        "preview/Dim strength": changed(\.preview.dimStrength), "preview/Outline where the window is now (dashed)": changed(\.preview.showCurrentOutline),
        "preview/Outline where neighbours will move": changed(\.preview.showNeighbourGoals),
        "motion/Speed": changed(\.snapDuration), "motion/Duration": changed(\.snapDuration), "motion/Transition speed": changed(\.preview.springResponse),
        "motion/Position": changed(\.hudPosition), "motion/Stays for": changed(\.hudSeconds),
    ]
}
