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

        preview(&s.preview)
        clamp(&s.hudSeconds, 0.3...10, d.hudSeconds, "The message duration")
        clamp(&s.snapDuration, 0...SnapSpeed.maxSeconds, d.snapDuration, "The snap duration")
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

        for i in s.customThemes.indices {
            if s.customThemes[i].name.isEmpty {
                s.customThemes[i].name = "Untitled"
                repairs.append("A custom theme with no name is now called Untitled.")
            }
            clamp(&s.customThemes[i].ring.opacity, 0...1, Theme.default.ring.opacity,
                  "Theme “\(s.customThemes[i].name)” ring opacity")
            let name = s.customThemes[i].name
            preview(&s.customThemes[i].preview, prefix: "Theme “\(name)” · ")
        }

        var seen = Set<String>()
        let unique = s.hotkeys.indices.filter { seen.insert(s.hotkeys[$0].id).inserted }
        if unique.count < s.hotkeys.count {
            repairs.append(count(s.hotkeys.count - unique.count, "duplicate shortcut") + " removed.")
            retainedArrayIndices["hotkeys"] = unique
            s.hotkeys = unique.map { s.hotkeys[$0] }
        }

        var cycleNames = Set(s.cycles.map(\.name))
        var nextSuffix: [String: Int] = [:]
        seen.removeAll()
        for index in s.cycles.indices {
            let name = s.cycles[index].name
            guard !seen.insert(name).inserted else { continue }
            var suffix = nextSuffix[name, default: 2]
            while !cycleNames.insert("\(name) \(suffix)").inserted { suffix += 1 }
            let renamed = "\(name) \(suffix)"
            nextSuffix[name] = suffix + 1
            s.cycles[index].name = renamed
            repairs.append("Renamed a duplicate cycle called “\(name)” to “\(renamed)”. Existing shortcuts still use the first cycle.")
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
