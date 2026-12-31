import CoreGraphics

public extension LearnedSplit {
    /// A legacy 1-window split explicitly pinned by Remember Split before single-window preferences moved into
    /// `soloLayouts`. Unpinned legacy 1-window entries stay ignored so stale auto-learned frames never shrink a lone window.
    var pinnedSoloEntry: (display: String, bundleID: String, rect: UnitRect)? {
        guard pinned == true, key.apps.count == 1, slots.count == 1 else { return nil }
        let slot = slots[0]
        guard slot.bundleID == key.apps[0], SoloLayout.isValidKey(key.display),
              SoloLayout.isValidKey(slot.bundleID), slot.rect.isValidSoloRect else { return nil }
        var rect = slot.rect
        if rect.x + rect.width > 1 { rect.width = 1 - rect.x }
        if rect.y + rect.height > 1 { rect.height = 1 - rect.y }
        guard rect.isValidSoloRect else { return nil }
        return (key.display, slot.bundleID, rect)
    }
}

public extension TesseraSettings {
    func soloLayout(on display: DisplayContext) -> SoloLayout? {
        display.id.hasTransientStorageKey ? nil : soloLayouts?[display.id.storageKey]
    }

    /// The display's single-window preferences, including any legacy pinned 1-window split saved by Remember Split.
    func effectiveSoloLayout(forDisplayKey key: String) -> SoloLayout {
        guard SoloLayout.isValidKey(key) else { return SoloLayout() }
        var layout = soloLayouts?[key] ?? SoloLayout()
        for split in learnedSplits {
            guard let entry = split.pinnedSoloEntry, entry.display == key else { continue }
            layout.keepApps.remove(entry.bundleID)
            layout.apps[entry.bundleID] = entry.rect
        }
        return layout
    }

    func effectiveSoloLayout(on display: DisplayContext) -> SoloLayout {
        display.id.hasTransientStorageKey ? SoloLayout() : effectiveSoloLayout(forDisplayKey: display.id.storageKey)
    }

    func hasSoloPreference(for bundleID: String?, on display: DisplayContext) -> Bool {
        guard let bundleID, SoloLayout.isValidKey(bundleID), !display.id.hasTransientStorageKey else { return false }
        let layout = effectiveSoloLayout(on: display)
        return layout.apps[bundleID] != nil || layout.keepApps.contains(bundleID)
    }

    mutating func setSoloLayout(_ layout: SoloLayout, on display: DisplayContext, preserving keptKey: String? = nil) {
        guard !display.id.hasTransientStorageKey else { return }
        let key = display.id.storageKey
        let previous = soloLayouts?[key]
        var bounded = layout
        var preservedApps: Set<String> = []
        var preservedKeepApps: Set<String> = []
        if let previous {
            for (app, rect) in layout.apps where previous.apps[app] != rect {
                preservedApps.insert(app)
            }
            preservedKeepApps = layout.keepApps.subtracting(previous.keepApps)
        }
        bounded.enforceCapacity(preservingApps: preservedApps,
                                preservingKeepApps: preservedKeepApps,
                                priorityKey: keptKey)
        var all = soloLayouts ?? [:]
        all[key] = bounded == SoloLayout() ? nil : bounded
        soloLayouts = all.isEmpty ? nil : all
    }

    /// Saves `frame` as `bundleID`'s single-window preference on `display`, clearing any keep exception and any
    /// legacy 1-window entry in `learnedSplits`.
    @discardableResult
    mutating func rememberSolo(_ frame: CGRect, for bundleID: String, on display: DisplayContext) -> Bool {
        let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
        guard !display.id.hasTransientStorageKey, SoloLayout.isValidKey(bundleID),
              let rect = SoloLayout.unitRect(for: frame, usable: usable) else { return false }
        var policy = soloLayout(on: display) ?? SoloLayout()
        policy.keepApps.remove(bundleID)
        policy.apps[bundleID] = rect
        setSoloLayout(policy, on: display, preserving: bundleID)
        learnedSplits = SplitMemory.forget(SplitKey(display: display.id.storageKey, bundleIDs: [bundleID]), in: learnedSplits)
        return true
    }

    /// Keeps `bundleID` in place when alone on `display`, clearing any saved frame and legacy 1-window split.
    @discardableResult
    mutating func keepSolo(_ bundleID: String, on display: DisplayContext) -> Bool {
        guard !display.id.hasTransientStorageKey, SoloLayout.isValidKey(bundleID) else { return false }
        var policy = soloLayout(on: display) ?? SoloLayout()
        policy.apps[bundleID] = nil
        policy.keepApps.insert(bundleID)
        setSoloLayout(policy, on: display, preserving: bundleID)
        learnedSplits = SplitMemory.forget(SplitKey(display: display.id.storageKey, bundleIDs: [bundleID]), in: learnedSplits)
        return true
    }

    /// Clears `bundleID`'s single-window preference on `display` from both `soloLayouts` and any legacy 1-window split.
    mutating func forgetSolo(_ bundleID: String, on display: DisplayContext) {
        guard !display.id.hasTransientStorageKey else { return }
        forgetSolo(bundleID, forDisplayKey: display.id.storageKey)
    }

    mutating func forgetSolo(_ bundleID: String, forDisplayKey key: String) {
        guard SoloLayout.isValidKey(key), SoloLayout.isValidKey(bundleID) else { return }
        if var policy = soloLayouts?[key] {
            policy.apps[bundleID] = nil
            policy.keepApps.remove(bundleID)
            var all = soloLayouts ?? [:]
            all[key] = policy == SoloLayout() ? nil : policy
            soloLayouts = all.isEmpty ? nil : all
        }
        learnedSplits = SplitMemory.forget(SplitKey(display: key, bundleIDs: [bundleID]), in: learnedSplits)
    }

    /// Forgets `keys` from `learnedSplits`; for any legacy pinned 1-window split among them, also clears any shadowed
    /// single-window preference in `soloLayouts` so a forgotten layout cannot resurface an older frame.
    mutating func forgetSplits(_ keys: [SplitKey]) {
        for key in keys {
            if let entry = learnedSplits.last(where: { $0.key == key && $0.pinnedSoloEntry != nil })?.pinnedSoloEntry {
                forgetSolo(entry.bundleID, forDisplayKey: entry.display)
            } else {
                learnedSplits = SplitMemory.forget(key, in: learnedSplits)
            }
        }
    }
}
