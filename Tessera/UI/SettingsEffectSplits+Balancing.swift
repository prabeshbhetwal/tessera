import SwiftUI
import TesseraCore

/// Contextual Live Preview scenes for snap rebalancing, snap learning, and corner-close choices.
extension SettingsSplitsEffect {
    var swapComparison: some View {
        let slots = [CGRect(x: 30, y: 30, width: 570, height: 510), CGRect(x: 620, y: 30, width: 350, height: 510)]
        let dropped = CGRect(x: 390, y: 8, width: 570, height: 510)
        let swaps = settings.dragSwapsWindows
        return comparison("A dropped on B", [slots[1], dropped], ["B", "A"], swaps ? "Places traded" : "A stays over B",
                          swaps ? slots : [slots[1], dropped], ["B", "A"])
    }

    var snapRebalanceEffect: SettingsEffect {
        SettingsEffect(
            summary: rebalancesOnSnap
                ? "Snapping a window to a corner or column with the Ring or a shortcut balances the remaining windows with no empty space."
                : learning
                    ? "Only the window you snapped moves; neighbouring windows stay where they were."
                    : "Turn on Learn from my adjustments to let neighbours rebalance after snapping.")
    }

    var snapRebalanceScopeEffect: SettingsEffect {
        SettingsEffect(
            summary: !rebalancesOnSnap
                ? "Turn on Rebalance neighbours after snapping to choose which displays rebalance."
                : settings.splitSnapRebalanceScope == .everyDisplay
                    ? "Even on an untiled screen, snapping one window pulls visible windows into a balanced layout."
                    : "Only displays that already hold a tiled group rebalance; loose windows stay untouched.",
            facts: [.init(rebalancesOnSnap ? "Scope" : "Saved scope",
                          settings.splitSnapRebalanceScope == .everyDisplay ? "Every display" : "Tiled displays only")])
    }

    var snapLearnEffect: SettingsEffect {
        SettingsEffect(
            summary: learnsFromSnaps
                ? "Balanced layouts created with the Ring or shortcuts are saved for those apps. Undo Last Move rolls back the save."
                : rebalancesOnSnap
                    ? "Windows still rebalance right away, while your previously saved splits stay unchanged."
                    : "Turn on Rebalance neighbours after snapping to save layouts from snaps.")
    }

    var cornerCloseEffect: SettingsEffect {
        SettingsEffect(
            summary: !fills
                ? "Turn on learning and closed-gap filling to apply this choice when a stacked corner window closes."
                : settings.splitCornerCloseAction == .expandPartner
                    ? "Closing a corner window expands the window stacked beside it to full height and leaves other columns steady."
                    : "Closing a corner window restores your saved full-screen split for the remaining apps when one exists.",
            facts: [.init(fills ? "Corner close" : "Saved choice",
                          settings.splitCornerCloseAction == .expandPartner ? "Expand stacked window" : "Restore saved split")])
    }

    var snapRebalanceComparison: some View {
        let row = GridGeometry.tiles(3, display: Self.display)
        let topRight = CGRect(x: 510, y: 295, width: 460, height: 245)
        let balanced = [
            CGRect(x: 30, y: 30, width: 460, height: 510),
            topRight,
            CGRect(x: 510, y: 30, width: 460, height: 245),
        ]
        let unaligned = [row[0], topRight, row[2]]
        return comparison(
            "Snap B to corner", row, ["A", "B", "C"],
            rebalancesOnSnap ? "A and C balance" : "Gap left behind",
            rebalancesOnSnap ? balanced : unaligned, ["A", "B", "C"],
            emptySpace: rebalancesOnSnap ? nil : CGRect(x: 510, y: 30, width: 460, height: 245))
    }

    var snapRebalanceScopeComparison: some View {
        let loose = [
            CGRect(x: 70, y: 90, width: 440, height: 390),
            CGRect(x: 340, y: 60, width: 460, height: 400),
        ]
        let leftHalf = CGRect(x: 30, y: 30, width: 460, height: 510)
        let every = rebalancesOnSnap && settings.splitSnapRebalanceScope == .everyDisplay
        let after = every
            ? [leftHalf, CGRect(x: 510, y: 30, width: 460, height: 510)]
            : [leftHalf, loose[1]]
        return comparison(
            "Loose windows", loose, ["A", "B"],
            every ? "B balances beside A" : "B stays untiled",
            after, ["A", "B"])
    }

    var snapLearnComparison: some View {
        let balanced = [
            CGRect(x: 30, y: 30, width: 460, height: 510),
            CGRect(x: 510, y: 295, width: 460, height: 245),
            CGRect(x: 510, y: 30, width: 460, height: 245),
        ]
        return comparison(
            "Snapped layout", balanced, ["A", "B", "C"],
            learnsFromSnaps ? "Saved as split" : "Saved splits kept",
            learnsFromSnaps ? balanced : [], ["A", "B", "C"])
    }

    var cornerCloseComparison: some View {
        let before = [
            CGRect(x: 30, y: 30, width: 340, height: 510),
            CGRect(x: 390, y: 30, width: 220, height: 510),
            CGRect(x: 630, y: 295, width: 340, height: 245),
            CGRect(x: 630, y: 30, width: 340, height: 245),
        ]
        let expanded = [
            before[0], before[1],
            CGRect(x: 630, y: 30, width: 340, height: 510),
        ]
        let restored = [
            CGRect(x: 30, y: 30, width: 440, height: 510),
            CGRect(x: 490, y: 30, width: 240, height: 510),
            CGRect(x: 750, y: 30, width: 220, height: 510),
        ]
        let restores = fills && settings.splitCornerCloseAction == .restoreSplit
        let after = !fills ? [before[0], before[1], before[3]] : restores ? restored : expanded
        return comparison(
            "Close C (corner)", before, ["A", "B", "C", "D"],
            !fills ? "Corner stays empty" : restores ? "Saved split restored" : "D expands to full height",
            after, ["A", "B", "D"],
            emptySpace: fills ? nil : before[2])
    }
}
