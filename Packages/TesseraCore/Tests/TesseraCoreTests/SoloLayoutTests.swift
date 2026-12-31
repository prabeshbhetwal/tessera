import Foundation
import Testing
import TesseraCore

@Suite struct SoloLayoutTests {
    private let usable = CGRect(x: -1400, y: 50, width: 1200, height: 800)
    private let current = CGRect(x: -1100, y: 250, width: 600, height: 400)
    private let centre = UnitRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
    private let app = "example.editor"

    @Test func defaultsAndModes() {
        var layout = SoloLayout()
        #expect(layout.mode == .fill && !layout.learn && !layout.restoreOnOpen)
        #expect(layout.custom == nil && layout.apps.isEmpty && layout.keepApps.isEmpty)
        #expect(layout.target(for: nil, current: current, usable: usable) == usable)
        for (mode, width) in [(SoloMode.third, 400.0), (.half, 600.0), (.twoThirds, 800.0)] {
            layout.mode = mode
            let expected = CGRect(x: usable.midX - width / 2, y: usable.minY, width: width, height: usable.height)
            #expect(layout.target(for: app, current: current, usable: usable) == expected)
        }
        layout.mode = .keep
        #expect(layout.target(for: app, current: current, usable: usable) == nil)
        layout.mode = .custom
        #expect(layout.target(for: app, current: current, usable: usable) == nil)
        layout.custom = centre
        #expect(layout.target(for: nil, current: usable, usable: usable) == current)
    }

    @Test func savedFrameOverridesAllModesAndScalesWithoutLearning() {
        var layout = SoloLayout()
        #expect(layout.remember(current, for: app, usable: usable) == true)
        #expect(layout.apps[app] == centre)
        let changed = CGRect(x: 800, y: -800, width: 1600, height: 1000)
        for mode in SoloMode.allCases {
            layout.mode = mode
            #expect(layout.target(for: app, current: current, usable: changed)
                    == CGRect(x: 1200, y: -550, width: 800, height: 500))
        }
        layout.mode = .keep
        #expect(layout.target(for: "example.other", current: current, usable: changed) == nil)
        #expect(layout.remember(current.offsetBy(dx: 12, dy: 0), for: app, usable: usable) == true)
        #expect(layout.apps[app]?.x == 0.26)
    }

    @Test func keepExceptionWinsUntilExplicitValidSaveEvenForTheSameFrame() {
        var layout = SoloLayout()
        layout.learn = true
        layout.apps[app] = centre
        layout.keepApps = [app, "example.other"]
        #expect(layout.target(for: app, current: usable, usable: usable) == nil)
        #expect(layout.target(for: "example.other", current: current, usable: usable) == nil)
        #expect(layout.remember(.zero, for: app, usable: usable) == false)
        #expect(layout.keepApps.contains(app))
        #expect(layout.remember(current, for: app, usable: usable) == true)
        #expect(layout.keepApps == ["example.other"])
        #expect(layout.target(for: app, current: usable, usable: usable) == current)
        #expect(layout.remember(current, for: app, usable: usable) == false)
    }

    @Test func clipsToUsableAndIgnoresRoundingNoise() {
        var layout = SoloLayout()
        let partlyOutside = CGRect(x: -1500, y: 450, width: 700, height: 500)
        #expect(layout.remember(partlyOutside, for: app, usable: usable) == true)
        let saved = UnitRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
        #expect(layout.apps[app] == saved)
        #expect(layout.remember(partlyOutside.offsetBy(dx: 1e-10, dy: -1e-10), for: app, usable: usable) == false)
        #expect(layout.apps[app] == saved)
        let fractional = CGRect(x: -1.2, y: -8.3, width: 123.4, height: 567.8)
        #expect(layout.remember(fractional.insetBy(dx: -2, dy: -2), for: app, usable: fractional) == true)
        #expect(layout.apps[app] == UnitRect(x: 0, y: 0, width: 1, height: 1))
    }

    @Test func invalidInputsCannotOverwriteOrClearPreferences() {
        var layout = SoloLayout()
        layout.apps[app] = centre
        layout.keepApps = [app]
        let unchanged = layout
        for invalid in [CGRect.zero, .null, .infinite,
                        CGRect(x: -1000, y: 80, width: -40, height: 40),
                        CGRect(x: -1000, y: 80, width: 40, height: -40),
                        CGRect(x: CGFloat.nan, y: 50, width: 20, height: 20),
                        CGRect(x: -1000, y: 80, width: CGFloat.infinity, height: 20)] {
            #expect(layout.remember(invalid, for: app, usable: usable) == false)
            #expect(layout.remember(current, for: app, usable: invalid) == false)
            #expect(layout.target(for: nil, current: current, usable: invalid) == nil)
        }
        #expect(layout.remember(current.offsetBy(dx: 2000, dy: 0), for: app, usable: usable) == false)
        for invalid in ["", " \n\t", SplitKey.unknownApp, "uuid:a|display:1"] {
            #expect(!SoloLayout.isValidKey(invalid))
            #expect(layout.remember(current, for: invalid, usable: usable) == false)
        }
        #expect(layout == unchanged)
    }

    @Test func badUnitRectanglesNeverBecomeTargets() {
        var layout = SoloLayout()
        layout.mode = .custom
        for invalid in [UnitRect(x: 0, y: 0, width: .nan, height: 1),
                        UnitRect(x: 0, y: 0, width: 0.5, height: 0),
                        UnitRect(x: -0.2, y: 0, width: 0.5, height: 1),
                        UnitRect(x: 0, y: 0.9, width: 1, height: 0.2)] {
            layout.apps[app] = invalid
            layout.custom = invalid
            #expect(layout.target(for: app, current: current, usable: usable) == nil)
        }
        layout.custom = UnitRect(x: 0, y: 0, width: 1.nextUp, height: 1)
        #expect(layout.target(for: nil, current: current, usable: usable) == usable)
    }

    @Test func rememberAndSetSoloLayoutCapEntriesAtCapacity() {
        var layout = SoloLayout()
        for i in 0..<(SoloLayout.capacity + 25) {
            let id = String(format: "example.app.%04d", i)
            #expect(layout.remember(current, for: id, usable: usable) == true)
        }
        #expect(layout.apps.count == SoloLayout.capacity)
        // A newly remembered app that sorts first is preserved while an older entry is evicted.
        #expect(layout.remember(current, for: "aaa.newest", usable: usable) == true)
        #expect(layout.apps.count == SoloLayout.capacity)
        #expect(layout.apps["aaa.newest"] == centre)

        var oversized = SoloLayout()
        for i in 0..<(SoloLayout.capacity + 15) {
            let id = String(format: "example.bulk.%04d", i)
            oversized.apps[id] = centre
            oversized.keepApps.insert(id)
        }
        let display = DisplayContext(
            id: DisplayID(vendor: 1, model: 2, serial: 3, uuid: nil),
            visibleFrame: usable,
            range: ColumnRange(minCols: 1, maxCols: 2, defaultCols: 2, maxRows: 1, isPortrait: false),
            profile: DisplayProfile(columns: 2))
        var settings = TesseraSettings.defaults
        settings.setSoloLayout(oversized, on: display)
        let stored = settings.soloLayout(on: display)
        #expect(stored?.apps.count == SoloLayout.capacity)
        #expect(stored?.keepApps.count == SoloLayout.capacity)
    }

    @Test func settingExplicitPreferenceAtCapacityPreservesEditedAppForAppsAndKeepApps() throws {
        let display = DisplayContext(
            id: DisplayID(vendor: 1, model: 2, serial: 3, uuid: nil),
            visibleFrame: usable,
            range: ColumnRange(minCols: 1, maxCols: 2, defaultCols: 2, maxRows: 1, isPortrait: false),
            profile: DisplayProfile(columns: 2))

        var full = SoloLayout()
        for i in 0..<SoloLayout.capacity {
            let id = String(format: "com.example.app.%04d", i)
            full.apps[id] = centre
            full.keepApps.insert(String(format: "com.example.keep.%04d", i))
        }
        var settings = TesseraSettings.defaults
        settings.setSoloLayout(full, on: display)

        // 1. Inserting a lexicographically-early or lexicographically-late app via setSoloLayout
        //    (matching CommandExecutor+Solo direct mutation) preserves the newly added entry.
        var editedApps = try #require(settings.soloLayout(on: display))
        let earlyApp = "aaa.explicit.saved"
        editedApps.apps[earlyApp] = UnitRect(x: 0, y: 0, width: 0.5, height: 1)
        settings.setSoloLayout(editedApps, on: display)
        let afterEarlyApp = try #require(settings.soloLayout(on: display))
        #expect(afterEarlyApp.apps.count == SoloLayout.capacity)
        #expect(afterEarlyApp.apps[earlyApp] == UnitRect(x: 0, y: 0, width: 0.5, height: 1))

        var editedLateApp = afterEarlyApp
        let lateApp = "zzz.explicit.saved"
        editedLateApp.apps[lateApp] = UnitRect(x: 0.5, y: 0, width: 0.5, height: 1)
        settings.setSoloLayout(editedLateApp, on: display)
        let afterLateApp = try #require(settings.soloLayout(on: display))
        #expect(afterLateApp.apps.count == SoloLayout.capacity)
        #expect(afterLateApp.apps[lateApp] == UnitRect(x: 0.5, y: 0, width: 0.5, height: 1))

        // 2. Same for keepApps (both lexicographically-early and lexicographically-late inserts).
        var editedEarlyKeep = afterLateApp
        let earlyKeep = "aaa.explicit.keep"
        editedEarlyKeep.keepApps.insert(earlyKeep)
        settings.setSoloLayout(editedEarlyKeep, on: display)
        let afterEarlyKeep = try #require(settings.soloLayout(on: display))
        #expect(afterEarlyKeep.keepApps.count == SoloLayout.capacity)
        #expect(afterEarlyKeep.keepApps.contains(earlyKeep))

        var editedLateKeep = afterEarlyKeep
        let lateKeep = "zzz.explicit.keep"
        editedLateKeep.keepApps.insert(lateKeep)
        settings.setSoloLayout(editedLateKeep, on: display)
        let afterLateKeep = try #require(settings.soloLayout(on: display))
        #expect(afterLateKeep.keepApps.count == SoloLayout.capacity)
        #expect(afterLateKeep.keepApps.contains(lateKeep))

        // 3. Explicit preserving: parameter on setSoloLayout protects the target even with no prior layout.
        var freshSettings = TesseraSettings.defaults
        var freshOver = full
        freshOver.apps["aaa.brand.new"] = centre
        freshOver.keepApps.insert("aaa.brand.new")
        freshSettings.setSoloLayout(freshOver, on: display, preserving: "aaa.brand.new")
        let freshStored = try #require(freshSettings.soloLayout(on: display))
        #expect(freshStored.apps.count == SoloLayout.capacity)
        #expect(freshStored.apps["aaa.brand.new"] == centre)
        #expect(freshStored.keepApps.count == SoloLayout.capacity)
        #expect(freshStored.keepApps.contains("aaa.brand.new"))

        // 4. SoloLayout.keep(_:) preserves the newly kept bundle ID at capacity and clears any saved frame.
        var keptLayout = full
        #expect(keptLayout.keep("aaa.direct.keep") == true)
        #expect(keptLayout.keepApps.count == SoloLayout.capacity)
        #expect(keptLayout.keepApps.contains("aaa.direct.keep"))
    }

    @Test func effectiveSoloLayoutPrefersLegacyPinnedSplitAndIgnoresUnpinned() {
        let display = DisplayContext(
            id: DisplayID(vendor: 19501, model: 3678, serial: 1129796938, uuid: nil),
            visibleFrame: CGRect(x: 0, y: 0, width: 3840, height: 1050),
            range: ColumnRange(minCols: 3, maxCols: 6, defaultCols: 5, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 6, gap: 0, padding: 0))
        let key = display.id.storageKey
        let t3 = "com.t3tools.t3code"
        let third = UnitRect(x: 1.0 / 3, y: 0, width: 1.0 / 3, height: 1)
        let wider = UnitRect(x: 0.20885416666666667, y: 0, width: 0.4578125, height: 1)

        var settings = TesseraSettings.defaults
        var stored = SoloLayout()
        stored.apps[t3] = third
        settings.setSoloLayout(stored, on: display)

        // Unpinned legacy 1-window split must NOT override soloLayouts or default fill.
        let unpinned = LearnedSplit(
            key: SplitKey(display: key, bundleIDs: [t3]),
            slots: [Slot(bundleID: t3, rect: wider)],
            updated: Date(timeIntervalSinceReferenceDate: 10),
            pinned: nil)
        settings.learnedSplits = [unpinned]
        #expect(settings.effectiveSoloLayout(on: display).apps[t3] == third)
        #expect(unpinned.pinnedSoloEntry == nil)

        // Pinned legacy 1-window split (saved by Remember Split) wins over stale soloLayouts and keepApps.
        var pinned = unpinned
        pinned.pinned = true
        stored.keepApps.insert(t3)
        settings.setSoloLayout(stored, on: display)
        settings.learnedSplits = [pinned]
        let effective = settings.effectiveSoloLayout(on: display)
        #expect(effective.apps[t3] == wider)
        #expect(!effective.keepApps.contains(t3))
        #expect(settings.hasSoloPreference(for: t3, on: display))
        #expect(effective.appTarget(for: t3, usable: display.visibleFrame) == wider.absolute(in: display.visibleFrame))

        // Transient displays never expose solo preferences.
        let transient = DisplayContext(
            id: DisplayID(vendor: 1, model: 2, serial: 3, uuid: nil, disambiguator: "display:9"),
            visibleFrame: display.visibleFrame, range: display.range, profile: display.profile)
        #expect(settings.effectiveSoloLayout(on: transient) == SoloLayout())
        #expect(!settings.hasSoloPreference(for: t3, on: transient))
    }

    @Test func rememberKeepForgetAndForgetSplitsReconcileSingleWindowEntries() {
        let screen = CGRect(x: 0, y: 0, width: 3840, height: 1050)
        let display = DisplayContext(
            id: DisplayID(vendor: 19501, model: 3678, serial: 1129796938, uuid: nil),
            visibleFrame: screen,
            range: ColumnRange(minCols: 3, maxCols: 6, defaultCols: 5, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 6, gap: 0, padding: 0))
        let key = display.id.storageKey
        let t3 = "com.t3tools.t3code"
        let staleThird = UnitRect(x: 1.0 / 3, y: 0, width: 1.0 / 3, height: 1)
        let savedFrame = CGRect(x: 802, y: 0, width: 1758, height: 1050)
        let pairKey = SplitKey(display: key, bundleIDs: [t3, "com.apple.Safari"])
        let pairSplit = LearnedSplit(
            key: pairKey,
            slots: [Slot(bundleID: t3, rect: UnitRect(x: 0, y: 0, width: 0.5, height: 1)),
                    Slot(bundleID: "com.apple.Safari", rect: UnitRect(x: 0.5, y: 0, width: 0.5, height: 1))],
            updated: Date(timeIntervalSinceReferenceDate: 1), pinned: true)
        let legacySoloKey = SplitKey(display: key, bundleIDs: [t3])
        let legacyPinnedSolo = LearnedSplit(
            key: legacySoloKey,
            slots: [Slot(bundleID: t3, rect: UnitRect(savedFrame, in: screen))],
            updated: Date(timeIntervalSinceReferenceDate: 2), pinned: true)

        // 1. rememberSolo works even when learnedSplits is full of 50 pinned multi-window splits,
        //    clears keepApps and removes any legacy 1-window split for that app.
        var settings = TesseraSettings.defaults
        var initialSolo = SoloLayout()
        initialSolo.keepApps.insert(t3)
        settings.setSoloLayout(initialSolo, on: display)
        let fullMulti = (0..<(SplitMemory.capacity - 1)).map { i in
            LearnedSplit(key: SplitKey(display: key, bundleIDs: ["app.\(i)", "peer.\(i)"]),
                         slots: [Slot(bundleID: "app.\(i)", rect: UnitRect(x: 0, y: 0, width: 0.5, height: 1)),
                                 Slot(bundleID: "peer.\(i)", rect: UnitRect(x: 0.5, y: 0, width: 0.5, height: 1))],
                         updated: Date(timeIntervalSinceReferenceDate: Double(i)), pinned: true)
        }
        settings.learnedSplits = fullMulti + [legacyPinnedSolo]
        let savedSolo = settings.rememberSolo(savedFrame, for: t3, on: display)
        #expect(savedSolo)
        #expect(settings.soloLayout(on: display)?.apps[t3] == UnitRect(savedFrame, in: screen))
        #expect(settings.soloLayout(on: display)?.keepApps.contains(t3) == false)
        #expect(SplitMemory.lookup(legacySoloKey, in: settings.learnedSplits) == nil)
        #expect(settings.learnedSplits.count == fullMulti.count)

        // 2. keepSolo sets keepApps, clears apps and removes any legacy 1-window split.
        settings.learnedSplits = [pairSplit, legacyPinnedSolo]
        let keptSolo = settings.keepSolo(t3, on: display)
        #expect(keptSolo)
        #expect(settings.soloLayout(on: display)?.keepApps.contains(t3) == true)
        #expect(settings.soloLayout(on: display)?.apps[t3] == nil)
        #expect(SplitMemory.lookup(legacySoloKey, in: settings.learnedSplits) == nil)
        #expect(SplitMemory.lookup(pairKey, in: settings.learnedSplits) == pairSplit)

        // 3. forgetSolo clears both soloLayouts and legacy 1-window split, pruning empty SoloLayout.
        settings.learnedSplits = [pairSplit, legacyPinnedSolo]
        settings.forgetSolo(t3, on: display)
        #expect(settings.soloLayouts == nil)
        #expect(!settings.hasSoloPreference(for: t3, on: display))
        #expect(settings.learnedSplits == [pairSplit])

        // 4. forgetSplits on a legacy pinned 1-window split (even behind a duplicate unpinned entry) also clears
        //    the shadowed soloLayouts entry, whereas forgetting only an unpinned 1-window split leaves soloLayouts intact.
        var shadowed = SoloLayout()
        shadowed.apps[t3] = staleThird
        shadowed.apps["com.other"] = staleThird
        let unpinnedLegacy = LearnedSplit(
            key: legacySoloKey,
            slots: [Slot(bundleID: t3, rect: UnitRect(savedFrame, in: screen))],
            updated: Date(timeIntervalSinceReferenceDate: 1), pinned: nil)
        settings.setSoloLayout(shadowed, on: display)
        settings.learnedSplits = [pairSplit, unpinnedLegacy, legacyPinnedSolo]
        settings.forgetSplits([legacySoloKey])
        #expect(settings.soloLayout(on: display)?.apps[t3] == nil)
        #expect(settings.soloLayout(on: display)?.apps["com.other"] == staleThird)
        #expect(settings.learnedSplits == [pairSplit])

        settings.setSoloLayout(shadowed, on: display)
        settings.learnedSplits = [pairSplit, unpinnedLegacy]
        settings.forgetSplits([legacySoloKey])
        #expect(settings.soloLayout(on: display)?.apps[t3] == staleThird)
        #expect(settings.learnedSplits == [pairSplit])
    }
}
