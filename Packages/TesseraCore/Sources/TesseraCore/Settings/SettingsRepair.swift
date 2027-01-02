import Foundation

extension SettingsValidation {
    /// Fixes every value `validate` would reject where the fix is obvious, and says what it changed, one sentence
    /// each. Load and import run it before `validate`, so one out-of-range number no longer sets the whole file
    /// aside; save and export stay strict. Valid settings come back unchanged with no repairs. `schemaVersion` is
    /// never touched: a version this build can't read is the caller's decision.
    public static func repair(_ input: TesseraSettings) -> (settings: TesseraSettings, repairs: [String]) {
        var retainedArrayIndices: [String: [Int]] = [:]
        return repair(input, retainedArrayIndices: &retainedArrayIndices)
    }

    /// Array identities for targeted writes back into the original JSON. Indices refer to the decoded input.
    static func repair(_ input: TesseraSettings, retainedArrayIndices: inout [String: [Int]])
        -> (settings: TesseraSettings, repairs: [String]) {
        var s = input
        var repairs: [String] = []
        let d = TesseraSettings.defaults

        /// Out of range moves to the nearest end; NaN or infinity takes `fallback`.
        func clamp(_ value: inout Double, _ range: ClosedRange<Double>, _ fallback: Double, _ what: String) {
            guard !(range.contains(value) && value.isFinite) else { return }
            let old = value
            value = value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
            repairs.append("\(what) was \(format(old)) and is now \(format(value)).")
        }
        func clamp(_ value: inout Int, _ range: ClosedRange<Int>, _ what: String) {
            guard !range.contains(value) else { return }
            let old = value
            value = min(max(value, range.lowerBound), range.upperBound)
            repairs.append("\(what) was \(old) and is now \(value).")
        }
        /// Zero, negative, NaN or infinite takes `fallback`.
        func positive(_ value: inout Double, _ fallback: Double, _ what: String) {
            guard !(value > 0 && value.isFinite) else { return }
            repairs.append("\(what) was \(format(value)) and is now \(format(fallback)).")
            value = fallback
        }
        func preview(_ value: inout PreviewSettings, prefix: String = "") {
            clamp(&value.opacity, 0...1, d.preview.opacity, prefix + "The preview fill opacity")
            clamp(&value.dimStrength, 0...1, d.preview.dimStrength, prefix + "The neighbour dim strength")
            clamp(&value.borderWidth, 0...SettingsGeometryLimits.maxBorderWidth, d.preview.borderWidth, prefix + "The preview border width")
            clamp(&value.cornerRadius, 0...SettingsGeometryLimits.maxCornerRadius, d.preview.cornerRadius, prefix + "The preview corner radius")
            clamp(&value.springResponse, 0...SettingsGeometryLimits.maxSpringResponse, d.preview.springResponse, prefix + "The preview transition speed")
        }

        if s.ring.wedges.count != 8 {
            repairs.append("The ring had \(s.ring.wedges.count) directions; they are back to the default eight.")
            s.ring.wedges = d.ring.wedges
        }

        positive(&s.sizing.minColumnWidth, d.sizing.minColumnWidth, "The minimum column width")
        positive(&s.sizing.idealColumnWidth, d.sizing.idealColumnWidth, "The ideal column width")
        positive(&s.sizing.maxColumnWidth, d.sizing.maxColumnWidth, "The maximum column width")
        positive(&s.sizing.minRowHeight, d.sizing.minRowHeight, "The minimum row height")
        let widthLimit = 0...SettingsGeometryLimits.maxColumnWidth
        clamp(&s.sizing.minColumnWidth, widthLimit, d.sizing.minColumnWidth, "The minimum column width")
        clamp(&s.sizing.idealColumnWidth, widthLimit, d.sizing.idealColumnWidth, "The ideal column width")
        clamp(&s.sizing.maxColumnWidth, widthLimit, d.sizing.maxColumnWidth, "The maximum column width")
        clamp(&s.sizing.minRowHeight, 0...SettingsGeometryLimits.maxRowHeight, d.sizing.minRowHeight, "The minimum row height")
        let widths = [s.sizing.minColumnWidth, s.sizing.idealColumnWidth, s.sizing.maxColumnWidth]
        if widths != widths.sorted() {
            let sorted = widths.sorted()
            (s.sizing.minColumnWidth, s.sizing.idealColumnWidth, s.sizing.maxColumnWidth) = (sorted[0], sorted[1], sorted[2])
            repairs.append("The minimum, ideal and maximum column widths were out of order and have been sorted.")
        }
        clamp(&s.sizing.maxColumns, 1...maxColumns, "The column limit")

        clamp(&s.defaultGap, 0...maxSpacing, d.defaultGap, "The default gap")
        clamp(&s.defaultPadding, 0...maxSpacing, d.defaultPadding, "The default padding")

        positive(&s.ring.flickDistance, d.ring.flickDistance, "The point threshold")
        positive(&s.ring.radius, d.ring.radius, "The ring radius")
        positive(&s.ring.thickness, d.ring.thickness, "The ring thickness")
        clamp(&s.ring.radius, SettingsGeometryLimits.ringRadius, d.ring.radius, "The ring radius")
        clamp(&s.ring.thickness, SettingsGeometryLimits.ringThickness, d.ring.thickness, "The ring thickness")
        clamp(&s.ring.flickDistance, 0...SettingsGeometryLimits.maxPointThreshold, d.ring.flickDistance, "The point threshold")
        if !directionsReachable(s.ring) {
            let old = s.ring.flickDistance
            s.ring.setPointing(true)
            repairs.append("The point threshold was \(format(old)), inside the ring, and is now \(format(s.ring.flickDistance)).")
        }
        if !(s.ring.deadZone >= 0 && s.ring.deadZone < s.ring.flickDistance) {
            // Unused since the ring's middle became the cancel area; only its shape is kept.
            s.ring.deadZone = min(d.ring.deadZone, s.ring.flickDistance / 2)
        }
        if !(s.ring.topBand >= 0 && s.ring.bottomBand >= 0 && s.ring.topBand + s.ring.bottomBand < 1) {
            repairs.append("The top and bottom bands didn’t fit together and are back to their defaults.")
            (s.ring.topBand, s.ring.bottomBand) = (d.ring.topBand, d.ring.bottomBand)
        }

        if let seen = s.ring.pointingHintsSeen, seen < 0 {
            s.ring.pointingHintsSeen = 0
            repairs.append("The pointing hint count was \(seen) and is now 0.")
        }

        preview(&s.preview)
        clamp(&s.hudSeconds, 0.3...10, d.hudSeconds, "The message duration")
        clamp(&s.snapDuration, 0...SnapSpeed.maxSeconds, d.snapDuration, "The snap duration")
        clamp(&s.splitNewWindowWait, 0...TesseraSettings.maxNewWindowWait, "The wait before tiling a new app")
        clamp(&s.dragSnap.sharedEdgePause, DragSnapSettings.pauseRange, d.dragSnap.sharedEdgePause, "The pause at shared edges")

        let usable = s.learnedSplits.indices.filter { i in s.learnedSplits[i].slots.allSatisfy { isUsable($0.rect) } }
        if usable.count < s.learnedSplits.count {
            repairs.append(count(s.learnedSplits.count - usable.count, "learned split") + " with an invalid size removed.")
        }
        let retainedSplits = SplitMemory.retained(usable) { s.learnedSplits[$0].pinned == true }
        if retainedSplits.count < usable.count {
            repairs.append(count(usable.count - retainedSplits.count, "oldest learned split")
                           + " removed to stay within \(SplitMemory.capacity).")
        }
        if retainedSplits.count < s.learnedSplits.count {
            retainedArrayIndices["learnedSplits"] = retainedSplits
            s.learnedSplits = retainedSplits.map { s.learnedSplits[$0] }
        }

        repairLayouts(&s, repairs: &repairs, retainedArrayIndices: &retainedArrayIndices)

        for key in s.soloLayouts?.keys.sorted() ?? [] {
            guard SoloLayout.isValidKey(key) else {
                s.soloLayouts?[key] = nil
                repairs.append("Removed a single-window layout without a stable display identifier.")
                continue
            }
            guard var layout = s.soloLayouts?[key] else { continue }
            if layout.custom?.isValidSoloRect == false {
                layout.custom = nil
                repairs.append("Removed an invalid custom single-window frame.")
            }
            let apps = layout.apps.filter { SoloLayout.isValidKey($0.key) && $0.value.isValidSoloRect }
            if apps.count != layout.apps.count {
                repairs.append(count(layout.apps.count - apps.count, "invalid single-window app frame") + " removed.")
                layout.apps = apps
            }
            if layout.apps.count > SoloLayout.capacity {
                let extra = layout.apps.count - SoloLayout.capacity
                for victim in layout.apps.keys.sorted().prefix(extra) { layout.apps.removeValue(forKey: victim) }
                repairs.append(count(extra, "single-window app frame") + " removed to stay within \(SoloLayout.capacity).")
            }
            let keepApps = layout.keepApps.filter(SoloLayout.isValidKey)
            if keepApps.count != layout.keepApps.count {
                repairs.append(count(layout.keepApps.count - keepApps.count, "invalid single-window exception") + " removed.")
                layout.keepApps = keepApps
            }
            if layout.keepApps.count > SoloLayout.capacity {
                let extra = layout.keepApps.count - SoloLayout.capacity
                for victim in layout.keepApps.sorted().prefix(extra) { layout.keepApps.remove(victim) }
                repairs.append(count(extra, "single-window exception") + " removed to stay within \(SoloLayout.capacity).")
            }
            s.soloLayouts?[key] = layout
        }

        for key in s.displayOverrides.keys.sorted() {
            guard var p = s.displayOverrides[key] else { continue }
            clamp(&p.columns, 1...maxColumns, "A saved display profile’s columns")
            clamp(&p.gap, 0...maxSpacing, d.defaultGap, "A saved display profile’s gap")
            clamp(&p.padding, 0...maxSpacing, d.defaultPadding, "A saved display profile’s padding")
            if var group = p.groupLayout {
                let defaults = GroupLayoutSettings.defaults
                clamp(&group.minimumTileWidth, GroupLayoutSettings.tileWidthRange, defaults.minimumTileWidth,
                      "A saved display profile’s minimum tile width")
                clamp(&group.minimumTileHeight, GroupLayoutSettings.tileHeightRange, defaults.minimumTileHeight,
                      "A saved display profile’s minimum tile height")
                clamp(&group.maximumColumns, GroupLayoutSettings.columnsRange, "A saved display profile’s maximum group columns")
                clamp(&group.maximumRows, GroupLayoutSettings.rowsRange, "A saved display profile’s maximum group rows")
                p.groupLayout = group
            }
            s.displayOverrides[key] = p
        }

        let builtInThemes = Set(Theme.builtIn.map(\.name))
        var takenThemeNames = builtInThemes.union(s.customThemes.map(\.name))
        var seenThemeNames = builtInThemes
        for i in s.customThemes.indices {
            if s.customThemes[i].name.isEmpty {
                var candidate = "Untitled"
                var suffix = 2
                while takenThemeNames.contains(candidate) { candidate = "Untitled \(suffix)"; suffix += 1 }
                s.customThemes[i].name = candidate
                takenThemeNames.insert(candidate)
                seenThemeNames.insert(candidate)
                repairs.append("A custom theme with no name is now called \(candidate).")
            } else if !seenThemeNames.insert(s.customThemes[i].name).inserted {
                let old = s.customThemes[i].name
                var suffix = 2
                while !takenThemeNames.insert("\(old) \(suffix)").inserted { suffix += 1 }
                let renamed = "\(old) \(suffix)"
                seenThemeNames.insert(renamed)
                s.customThemes[i].name = renamed
                repairs.append("Renamed a custom theme called “\(old)” to “\(renamed)”.")
            }
            let name = s.customThemes[i].name
            clamp(&s.customThemes[i].ring.opacity, 0...1, Theme.default.ring.opacity,
                  "Theme “\(name)” ring opacity")
            func fixHex(_ value: inout String, fallback: String, label: String) {
                guard !isValidHex(value) else { return }
                value = fallback
                repairs.append("Reset Theme “\(name)” \(label) to its default.")
            }
            fixHex(&s.customThemes[i].ring.fillHex, fallback: Theme.default.ring.fillHex, label: "ring colour")
            fixHex(&s.customThemes[i].ring.strokeHex, fallback: Theme.default.ring.strokeHex, label: "lines and icons colour")
            fixHex(&s.customThemes[i].ring.gridHex, fallback: Theme.default.ring.gridHex, label: "grid colour")
            fixHex(&s.customThemes[i].accentHex, fallback: Theme.default.accentHex, label: "selected layout colour")
            fixHex(&s.customThemes[i].previewHex, fallback: Theme.default.previewHex, label: "snap preview colour")
            fixHex(&s.customThemes[i].labelHex, fallback: Theme.default.labelHex, label: "label colour")
            fixHex(&s.customThemes[i].labelTextHex, fallback: Theme.default.labelTextHex, label: "label text colour")
            fixHex(&s.customThemes[i].outlineHex, fallback: Theme.default.outlineHex, label: "current frame outline colour")
            fixHex(&s.customThemes[i].dimHex, fallback: Theme.default.dimHex, label: "dimming colour")
            preview(&s.customThemes[i].preview, prefix: "Theme “\(name)” · ")
        }

        var seen = Set<String>()
        var duplicateHotkeys = 0
        var disallowedHotkeys = 0
        var retainedHotkeys: [Int] = []
        for index in s.hotkeys.indices {
            if isDisallowedHotkeyCommand(s.hotkeys[index].command) {
                disallowedHotkeys += 1
                continue
            }
            if s.hotkeys[index].id.isEmpty {
                let id = UUID().uuidString
                s.hotkeys[index].id = id
                seen.insert(id)
                repairs.append("Gave a shortcut without an identifier its own identifier.")
            } else if !seen.insert(s.hotkeys[index].id).inserted {
                duplicateHotkeys += 1
                continue
            }
            if case let .apply(target, display) = s.hotkeys[index].command, case let .span(_, band) = target,
               !isValidTarget(target) {
                s.hotkeys[index].command = .apply(.span(columns: 1...1, band: band), display: display)
                repairs.append("Reset an invalid column range on shortcut “\(s.hotkeys[index].id)” to column 1.")
            }
            retainedHotkeys.append(index)
        }
        if duplicateHotkeys > 0 { repairs.append(count(duplicateHotkeys, "duplicate shortcut") + " removed.") }
        if disallowedHotkeys > 0 { repairs.append(count(disallowedHotkeys, "unsupported internal shortcut") + " removed.") }
        if retainedHotkeys.count < s.hotkeys.count {
            retainedArrayIndices["hotkeys"] = retainedHotkeys
            s.hotkeys = retainedHotkeys.map { s.hotkeys[$0] }
        }

        var cycleNames = Set(s.cycles.map(\.name))
        var nextSuffix: [String: Int] = [:]
        seen.removeAll()
        for index in s.cycles.indices {
            if s.cycles[index].name.isEmpty {
                var candidate = "Untitled"
                var suffix = 2
                while cycleNames.contains(candidate) { candidate = "Untitled \(suffix)"; suffix += 1 }
                s.cycles[index].name = candidate
                cycleNames.insert(candidate)
                seen.insert(candidate)
                repairs.append("A cycle with no name is now called \(candidate).")
            } else {
                let name = s.cycles[index].name
                if !seen.insert(name).inserted {
                    var suffix = nextSuffix[name, default: 2]
                    while !cycleNames.insert("\(name) \(suffix)").inserted { suffix += 1 }
                    let renamed = "\(name) \(suffix)"
                    nextSuffix[name] = suffix + 1
                    s.cycles[index].name = renamed
                    repairs.append("Renamed a duplicate cycle called “\(name)” to “\(renamed)”. Existing shortcuts still use the first cycle.")
                }
            }
            for stepIndex in s.cycles[index].steps.indices {
                let step = s.cycles[index].steps[stepIndex]
                if case let .span(_, band) = step, !isValidTarget(step) {
                    s.cycles[index].steps[stepIndex] = .span(columns: 1...1, band: band)
                    repairs.append("Reset an invalid column range in cycle “\(s.cycles[index].name)” to column 1.")
                }
            }
        }

        let usableKeys = s.trigger.keyCodes.intersection(triggerModifierKeys)
        if s.trigger.keyCodes.isEmpty {
            s.trigger = d.trigger
            repairs.append("The trigger had no keys and is back to its default.")
        } else if usableKeys.isEmpty {
            s.trigger = d.trigger
            repairs.append("The trigger had no usable modifier keys and is back to its default.")
        } else if usableKeys != s.trigger.keyCodes {
            s.trigger.keyCodes = usableKeys
            repairs.append("Removed keys from the trigger that couldn’t open the Ring. Kept its modifier keys.")
        }
        return (s, repairs)
    }

    private static func format(_ value: Double) -> String { String(format: "%g", value) }

    private static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}
