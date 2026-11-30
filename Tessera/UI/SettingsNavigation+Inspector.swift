import TesseraCore

/// Keyboard edits and VoiceOver actions can change a control without moving the pointer.
@MainActor
extension SettingsNavigation {
    func inspectChange(from old: TesseraSettings, to new: TesseraSettings) {
        let changePane = showsResults ? inspectedEntry.flatMap { SettingsPane(key: $0.pane) } ?? pane : pane
        if changePane == .shortcuts, old.hotkeys != new.hotkeys {
            let previous = Dictionary(uniqueKeysWithValues: old.hotkeys.map { ($0.id, $0) })
            hotkeyID = new.hotkeys.first { previous[$0.id] != $0 }?.id ?? hotkeyID
            inspectedEntry = nil
            return
        }
        if changePane == .cycles, old.cycles != new.cycles {
            cycleName = new.cycles.first { !old.cycles.contains($0) }?.name ?? new.cycles.first?.name
            inspectedEntry = nil
            return
        }
        if changePane == .displays, old.displayOverrides != new.displayOverrides {
            let modified = new.displayOverrides.keys.sorted().first { old.displayOverrides[$0] != new.displayOverrides[$0] }
            displayKey = modified ?? old.displayOverrides.keys.sorted().first { new.displayOverrides[$0] == nil }
            if let key = displayKey, let previous = old.displayOverrides[key], let current = new.displayOverrides[key] {
                if previous.columns != current.columns { inspect("Columns", in: "displays") }
                else if previous.gap != current.gap { inspect("Gap", in: "displays") }
                else if previous.padding != current.padding { inspect("Padding", in: "displays") }
            } else if modified == nil { inspect("Display profile", in: "displays") }
            return
        }
        let entries = SettingsCatalog.entries.filter { $0.pane == changePane.key }
        let matches = entries.filter { entry in
            if let toggle = SearchQuickToggles.switch(for: entry) {
                return old[keyPath: toggle.path] != new[keyPath: toggle.path]
            }
            return Self.valueChanges[entry.id]?(old, new) == true
        }
        // Keep an explicitly chosen composite action or preset when it changed multiple values.
        if matches.count == 1 {
            inspectedEntry = matches[0]
        } else if matches.count > 1, inspectedEntry?.anchor != "Restore Defaults",
                  !matches.contains(where: { $0.id == inspectedEntry?.id }) {
            // Editing a built-in colour also forks its theme. Show the edited colour in that case.
            inspectedEntry = changePane == .overlay && old.customThemes != new.customThemes
                ? matches.first(where: { $0.section.contains("colours") }) ?? matches[0] : matches[0]
        }
    }

    private static func changed<T: Equatable>(_ path: KeyPath<TesseraSettings, T>) -> (TesseraSettings, TesseraSettings) -> Bool {
        { $0[keyPath: path] != $1[keyPath: path] }
    }

    private static let valueChanges: [String: (TesseraSettings, TesseraSettings) -> Bool] = [
        "general/Launch at login": changed(\.launchAtLogin), "general/Icon": changed(\.menuBarIcon),
        "displays/New displays gap": changed(\.defaultGap), "displays/New displays padding": changed(\.defaultPadding),
        "displays/Minimum column width": changed(\.sizing.minColumnWidth),
        "displays/Ideal column width": changed(\.sizing.idealColumnWidth),
        "displays/Maximum column width": changed(\.sizing.maxColumnWidth),
        "displays/Minimum portrait row height": changed(\.sizing.minRowHeight),
        "displays/Column limit": changed(\.sizing.maxColumns),
        "splits/When a window is minimised": changed(\.splitOnMinimise),
        "splits/When a window closes but its app keeps running": changed(\.splitOnCloseKeepsRunning),
        "splits/Make room on": changed(\.splitNewWindowScope), "splits/Wait before tiling a new app": changed(\.splitNewWindowWait),
        "splits/Restore last order": changed(\.splitRestoresOrder),
        "splits/Empty space when order changes": changed(\.splitGapPlacement), "splits/Learned splits": changed(\.learnedSplits),
        "excludedApps/Apps": changed(\.excludedBundleIDs),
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
        "motion/Duration": changed(\.snapDuration), "motion/Spring response": changed(\.preview.springResponse),
        "feedback/Position": changed(\.hudPosition), "feedback/Stays for": changed(\.hudSeconds),
        "feedback/Show Tips Again": changed(\.help.seenMoments), "updates/Frequency": changed(\.updates.interval),
    ]
}
