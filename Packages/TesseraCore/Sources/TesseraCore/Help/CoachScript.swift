import Foundation

public enum CoachAction: Equatable, Sendable {
    case next, done, skip, tileEvenly, undoSplitChange, forgetSplit, undoMove, openSplitsSettings, tileAll

    public var label: String {
        switch self {
        case .next: "Show Me More"
        case .done: "Done"
        case .skip: "Skip"
        case .tileEvenly: "Tile Evenly Instead"
        case .undoSplitChange, .undoMove: "Undo"
        case .forgetSplit: "Forget This Split"
        case .openSplitsSettings: "Open Splits Settings"
        case .tileAll: "Tile All Windows"
        }
    }
}

public enum CoachSpotlight: Equatable, Sendable { case windows, seam }

public struct CoachStep: Equatable, Sendable {
    public var title: String
    public var body: String
    /// The first action is the primary (accent) button.
    public var actions: [CoachAction]
    public var spotlight: CoachSpotlight
    /// Advance when a `.splitLearned` for the same key arrives.
    public var waitsForLearn: Bool

    public init(
        title: String,
        body: String,
        actions: [CoachAction],
        spotlight: CoachSpotlight = .windows,
        waitsForLearn: Bool = false
    ) {
        self.title = title
        self.body = body
        self.actions = actions
        self.spotlight = spotlight
        self.waitsForLearn = waitsForLearn
    }
}

public enum CoachScript {
    /// Shown instead of running an action when the display no longer holds the event's apps.
    public static let changed = "These windows have changed since then."

    /// `dragTour` false (learning or neighbour resizing is off) leaves out the "drag this edge" steps for a Tile:
    /// a drag would neither move the neighbours nor teach a split, so the step could never finish. `canUndoMove` false (a
    /// newer move has been made since) leaves out an Undo that could only fail.
    public static func steps(for event: HelpEvent, dragTour: Bool = true, canUndoMove: Bool = true,
                             tileShortcut: String? = "⌃⌥T by default") -> [CoachStep] {
        let tileAction = tileShortcut.map { "Tile All Windows (\($0))" } ?? "Tile All Windows"
        let apps = event.apps
        let n = apps.count
        let followers = CoachCopy.list(Array(apps.dropFirst()))
        // Without a marker the moves left no undo step of their own, so there is nothing for the card to undo.
        let undo: [CoachAction] = event.undoMarker == nil || !canUndoMove ? [] : [.undoMove]
        switch event.kind {
        case .tiled(let usedSplit):
            if let grid = event.groupGrid, !usedSplit {
                return [CoachStep(
                    title: "Tiled in a grid",
                    body: "Tessera used \(arrangement(grid)) to fit \(n) windows on \(event.displayName).",
                    actions: [.done])]
            }
            // The resize tour's spotlight needs the first two windows to face across the tiling axis.
            let tolerance = SplitLearner.overlapTolerance
            let singleLine = zip(event.frames, event.frames.dropFirst()).allSatisfy { first, next in
                event.portrait ? next.maxY <= first.minY + tolerance : next.minX >= first.maxX - tolerance
            }
            let first: CoachStep
            if usedSplit, let split = event.split {
                let sizes = singleLine ? ": " + CoachCopy.shares(apps: apps, frames: event.frames, usable: event.usable,
                                                              portrait: event.portrait) : ""
                first = CoachStep(
                    title: "Tiled with your split",
                    body: "You taught Tessera this split for \(CoachCopy.list(apps)) on \(CoachCopy.day(split.updated))\(sizes). Tile Evenly keeps it saved.",
                    actions: [.next, .tileEvenly, .done])
            } else {
                first = CoachStep(
                    title: "Tiled in equal shares",
                    body: "Tessera has no split for \(CoachCopy.list(apps)) on \(event.displayName) yet, so each got \(CoachCopy.equalShare(n)).",
                    actions: [.next, .done])
            }
            guard n >= 2 else {
                var only = first
                only.actions = [.done]
                return [only]
            }
            guard dragTour, singleLine else {
                var only = first
                only.actions.removeAll { $0 == .next }
                return [only]
            }
            let saved = (usedSplit && event.split != nil) ? "your new split" : "your split"
            return [
                first,
                CoachStep(
                    title: "Try it: drag this edge",
                    body: "Make \(apps[0]) \(event.portrait ? "shorter" : "narrower"). \(followers) will move with it.",
                    actions: [.skip], spotlight: .seam, waitsForLearn: true),
                CoachStep(
                    title: "\(followers) followed",
                    body: "Tessera saved this as \(saved) for these \(n) apps. \(tileAction) brings it back any time.",
                    actions: [.done, .undoSplitChange]),
            ]
        case .tiledEvenly(let hasSplit):
            let layout = if let grid = event.groupGrid, grid.columns == 2, grid.rows == 2 {
                n == 3 ? "Each window got a quarter, leaving one quarter empty."
                    : "Each window got a quarter in a 2 × 2 grid."
            } else if let grid = event.groupGrid {
                "Each window got an equal tile in \(arrangement(grid))."
            } else {
                "Each window got \(CoachCopy.equalShare(n))."
            }
            let learning = hasSplit
                ? "Your split for these apps is kept for the next Tile All Windows. Adjustments now aren’t saved."
                : "Tile Evenly doesn’t save what you change afterwards."
            return [CoachStep(title: "Tiled evenly", body: "\(layout) \(learning)", actions: [.done])]
        case .tilePartial(let moved, let total, let stuck):
            let who = stuck.isEmpty ? "Some windows" : CoachCopy.list(stuck)
            return [CoachStep(
                title: "Tiled \(moved) of \(total) windows",
                body: "\(who) couldn’t reach the requested size." + (undo.isEmpty ? "" : " Undo puts the windows back."),
                actions: undo + [.done])]
        case .neighboursFollowed(let changed, let others):
            return [CoachStep(
                title: "Neighbours followed",
                body: "You resized \(changed), so \(CoachCopy.list(others)) moved to fill the space. You can turn this off in Settings › Splits.",
                actions: [.done] + undo + [.openSplitsSettings])]
        case .lastWindow(let app, let personalised):
            let reason = personalised ? "its saved size and position" : "the display’s last-window layout"
            return [CoachStep(
                title: "One window remains",
                body: "\(app) is now alone, so Tessera applied \(reason). Change this in Settings › Displays.",
                actions: [.done] + undo)]
        case .gapFilled(let closed, let filled, let usedSplit, let minimised):
            let gone = CoachCopy.list(closed) + (minimised ? (closed.count == 1 ? " was minimised" : " were minimised") : " closed")
            if usedSplit, event.split == nil {
                return [CoachStep(
                    title: "Remembered sizes restored",
                    body: "\(gone), so Tessera gave the freed space to the remaining apps in remembered size order.",
                    actions: [.done] + undo + [.openSplitsSettings])]
            }
            let body = usedSplit
                ? "\(gone), so \(CoachCopy.list(apps)) went back to your split for these apps instead of leaving a gap."
                : "\(gone), so \(CoachCopy.list(filled)) grew into the space. Tessera picks the window beside it you used last."
            return [CoachStep(
                title: "Space filled", body: body + " You can turn this off in Settings › Splits.",
                actions: [.done] + undo + [.openSplitsSettings])]
        case .gapLeftOpen(let reason):
            return [CoachStep(title: "Space left open",
                              body: "\(reason) Use Tile Evenly to arrange the windows in equal shares.",
                              actions: [.done, .openSplitsSettings])]
        case .windowJoined(let joined, let usedSplit, let restored):
            let opened = CoachCopy.list(joined)
            let came = opened + (restored ? " came back" : " opened")
            let body = if usedSplit {
                "\(came), so \(CoachCopy.list(apps)) went back to your split for these apps."
            } else if let grid = event.groupGrid {
                "\(came), so Tessera made room using \(arrangement(grid)). Tessera can remember your adjustments to this arrangement."
            } else if restored {
                "\(came), so Tessera made room in the tiled group."
            } else {
                "\(came), so each window got \(CoachCopy.equalShare(n)). Adjust them by hand and Tessera remembers it for these apps."
            }
            return [CoachStep(
                title: "Made room for \(opened)", body: body + " You can turn this off in Settings › Splits.",
                actions: [.done] + undo + [.openSplitsSettings])]
        case .splitLearned:
            return [CoachStep(
                title: "Saved as your split",
                body: "Next time \(CoachCopy.list(apps)) are on \(event.displayName), \(tileAction) puts them back like this.",
                actions: [.done, .forgetSplit])]
        case .splitNotLearned(let reason):
            return [CoachStep(
                title: "Not saved as a split",
                body: "\(reason). \(tileAction) chooses a layout that fits these windows.",
                actions: [.tileAll, .done])]
        case .splitForgotten:
            return [forgotten(event, tileShortcut: tileShortcut)]
        case .snapped(let app, let frame, let neighbours, let filled, let cycle):
            let step = cycle.map { "Step \($0.step) of \($0.count) in your “\($0.name)” cycle: " } ?? ""
            let dropped = event.source == .hand ? "You dropped \(app) at the edge of the screen. " : ""
            var body = "\(dropped)\(step)\(app) now takes up \(CoachCopy.placement(frame, usable: event.usable, display: event.displayName))"
            if !neighbours.isEmpty { body += ", and Tessera fitted \(CoachCopy.list(neighbours)) around it" }
            body += "."
            if !filled.isEmpty { body += " \(CoachCopy.list(filled)) filled the space it left." }
            guard !neighbours.isEmpty || !filled.isEmpty else {
                return [CoachStep(title: "\(app) snapped", body: body, actions: [.done])]
            }
            return [CoachStep(title: "\(app) snapped", body: body + " You can turn this off in Settings › Splits.",
                              actions: [.done, .openSplitsSettings])]
        case .swapped(let app, let other, let adjusted):
            let sizes = adjusted ? " One of them wouldn’t take the other’s size, so Tessera fitted the tiles around them." : ""
            return [CoachStep(
                title: "\(app) and \(other) swapped",
                body: "You dropped \(app) on \(other), so they traded places.\(sizes) You can turn this off in Settings › Splits.",
                actions: [.done] + undo + [.openSplitsSettings])]
        case .undone(let windows, let stoppedTile, let left):
            let back = windows == 1 ? "put the window back where it was." : "put \(windows) windows back where they were."
            let done: String? = if windows > 0 {
                (stoppedTile ? "Undo stopped it partway and " : "Tessera ") + back
            } else if stoppedTile {
                "Undo stopped it partway."
            } else {
                left.isEmpty ? "Nothing had to move: everything was already back where it was." : nil
            }
            let missed = left.isEmpty ? nil : "\(CoachCopy.list(left)) \(left.count == 1 ? "wasn’t" : "weren’t") moved back."
            return [CoachStep(
                title: stoppedTile ? "Tiling didn’t finish" : "Last move undone",
                body: [done, missed].compactMap { $0 }.joined(separator: " "),
                actions: [.done])]
        case .redone(let windows, let left):
            let done: String? = switch windows {
            case 0: left.isEmpty ? "Nothing had to move: everything was already there." : nil
            case 1: "Tessera moved the window back to where it was before Undo."
            default: "Tessera moved \(windows) windows back to where they were before Undo."
            }
            let missed = left.isEmpty ? nil : "\(CoachCopy.list(left)) \(left.count == 1 ? "isn’t" : "aren’t") back in place."
            return [CoachStep(title: "Last move redone", body: [done, missed].compactMap { $0 }.joined(separator: " "),
                              actions: [.done])]
        case .arranged(let report, let reasons):
            return [arranged(report, reasons: reasons, undo: undo)]
        case .layoutSaved(let name, let windows, let updated):
            return [layoutSaved(name, windows: windows, updated: updated)]
        case .stopped(let command, let reason):
            let title = switch command {
            case .tile: "Tiling didn’t finish"
            case .snap(let app): "\(app) didn’t finish moving"
            case .swap(let app, let other): "\(app) and \(other) didn’t swap"
            case .undo: "Undo didn’t finish"
            case .redo: "Redo didn’t finish"
            case .arrange(.desk): "Restore My Desk didn’t finish"
            case .arrange(.layout(let name)): "“\(name)” wasn’t applied"
            }
            let body = switch reason {
            case .undone: "Undo stopped it, and no windows moved."
            case .overtaken: "A newer command took over."
            case .failed(let message): CoachCopy.sentence(message)
            }
            return [CoachStep(title: title, body: body, actions: [.done])]
        }
    }

    private static func arrangement(_ grid: HelpEvent.GroupGrid) -> String {
        grid.usesFullHeightSide ? "one full-height half and two quarters" : "a \(grid.columns) × \(grid.rows) grid"
    }

    /// After Forget This Split.
    public static func forgotten(_ event: HelpEvent, tileShortcut: String? = "⌃⌥T by default") -> CoachStep {
        let tileAction = tileShortcut.map { "Tile All Windows (\($0))" } ?? "Tile All Windows"
        return CoachStep(
            title: "Split forgotten",
            body: "Tessera forgot its split for \(CoachCopy.list(event.apps)) on \(event.displayName). The next \(tileAction) chooses a layout for them again.",
            actions: [.undoSplitChange, .done])
    }
}
