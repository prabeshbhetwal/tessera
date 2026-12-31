import TesseraCore

enum WindowLayoutPolicy {
    /// Everything that shapes a layout except the remembered splits: work under way took what it needs from those when it
    /// began, and Tessera learning one doesn't call that work off. An edit by the user does (see `configurationChanged`).
    static func matches(_ a: TesseraSettings, _ b: TesseraSettings, display: String) -> Bool {
        a.learnSplits == b.learnSplits && a.splitReflowsNeighbours == b.splitReflowsNeighbours
            && a.splitRebalancesOnSnap == b.splitRebalancesOnSnap
            && a.splitSnapRebalanceScope == b.splitSnapRebalanceScope
            && a.splitLearnsFromSnaps == b.splitLearnsFromSnaps
            && a.splitFillsClosedGap == b.splitFillsClosedGap
            && a.splitCornerCloseAction == b.splitCornerCloseAction
            && a.splitOnMinimise == b.splitOnMinimise && a.splitOnCloseKeepsRunning == b.splitOnCloseKeepsRunning
            && a.splitTilesNewWindow == b.splitTilesNewWindow && a.splitNewWindowScope == b.splitNewWindowScope
            && a.splitNewWindowWait == b.splitNewWindowWait && a.splitJoinOverflowAction == b.splitJoinOverflowAction
            && a.splitInstantRollback == b.splitInstantRollback && a.splitRestoresOrder == b.splitRestoresOrder
            && a.splitGapPlacement == b.splitGapPlacement && a.splitGapWhenGrowing == b.splitGapWhenGrowing
            && Set(a.excludedBundleIDs) == Set(b.excludedBundleIDs)
            && Set(a.autoTileExcludedBundleIDs) == Set(b.autoTileExcludedBundleIDs)
            && a.defaultGap == b.defaultGap && a.defaultPadding == b.defaultPadding && a.sizing == b.sizing
            && a.displayOverrides[display] == b.displayOverrides[display]
            && a.soloLayouts?[display] == b.soloLayouts?[display]
            && a.effectiveSoloLayout(forDisplayKey: display) == b.effectiveSoloLayout(forDisplayKey: display)
    }

    static func sameSplits(_ a: TesseraSettings, _ b: TesseraSettings, display: String) -> Bool {
        a.learnedSplits.filter { $0.key.display == display } == b.learnedSplits.filter { $0.key.display == display }
    }
}
