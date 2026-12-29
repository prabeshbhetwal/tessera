extension CoachScript {
    /// After a named layout or Restore My Desk.
    static func arranged(_ report: ArrangeReport, reasons: [String], undo: [CoachAction]) -> CoachStep {
        let title = switch report.subject {
        case .desk where report.oldest == .notReached: "There’s no older desk"
        case .desk where report.oldest != nil: "That’s the oldest desk"
        case .desk where report.moved == 0 && report.skips.isEmpty && report.settled > 0: "Your desk is already in place"
        case .desk where report.placed == 0: "Your desk wasn’t restored"
        case .desk: "Desk restored"
        case .layout(let name) where report.placed == 0: "“\(name)” had nothing to move"
        case .layout(let name): "“\(name)” applied"
        }
        if let oldest = report.oldest {
            let from = report.from.map { from in
                oldest == .inPlace ? "This desk is from \(from). " : "The oldest is from \(from), and not every window would go back to it. "
            }
            return CoachStep(title: title, body: (from ?? "")
                + "Tessera remembers no older one that’s different. Move a window and Restore My Desk starts again from the newest.",
                actions: [.done] + undo)
        }
        var body = [placed(report)]
        if let from = report.from {
            body.append("This desk is from \(from). Restore My Desk again "
                + (report.triesAgain ? "gives the windows that wouldn’t move one more try." : "goes back one further."))
        }
        if !reasons.isEmpty {
            let shown = reasons.prefix(6)
            let more = reasons.count > shown.count ? ", and \(reasons.count - shown.count) more" : ""
            body.append("Skipped \(report.skips.count): \(shown.joined(separator: ", "))\(more).")
        }
        if report.away > 0 {
            body.append(report.away == 1 ? "1 more is minimised, hidden or on another desktop, so it stayed there."
                : "\(report.away) more are minimised, hidden or on another desktop, so they stayed there.")
        }
        if case .layout = report.subject { body.append("Windows the layout doesn’t include stayed where they were.") }
        return CoachStep(title: title, body: body.joined(separator: " "), actions: [.done] + undo)
    }

    private static func placed(_ report: ArrangeReport) -> String {
        func windows(_ count: Int) -> String { count == 1 ? "1 window" : "\(count) windows" }
        if report.placed == 0 { return "No windows moved." }
        if report.moved == 0 {
            return report.skips.isEmpty ? "Every window was already in place."
                : "\(windows(report.settled)) \(report.settled == 1 ? "was" : "were") already in place."
        }
        let moved = "Tessera moved \(windows(report.moved))\(report.subject == .desk ? " back" : " into place")."
        guard report.settled > 0 else { return moved }
        return moved + " \(report.settled) \(report.settled == 1 ? "was" : "were") already there."
    }

    static func layoutSaved(_ name: String, windows: Int, updated: Bool) -> CoachStep {
        CoachStep(
            title: updated ? "“\(name)” updated" : "“\(name)” saved",
            body: "It remembers where \(windows == 1 ? "1 window is" : "\(windows) windows are"), by app and position. "
                + "Apply it from the menu bar or Settings › Splits, or give it a shortcut.",
            actions: [.done, .openSplitsSettings])
    }
}
