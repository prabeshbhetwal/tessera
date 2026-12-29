/// What applying a layout or restoring the desk did, and how Tessera says it.
public struct ArrangeReport: Equatable, Sendable {
    public enum Subject: Equatable, Sendable {
        case layout(String)
        case desk
    }

    /// There was no older desk to go back to, so nothing was tried.
    public enum Oldest: Equatable, Sendable {
        case inPlace
        /// A window never got to its place there.
        case notReached
    }

    public var subject: Subject
    public var moved: Int
    /// Windows that were already in place.
    public var settled: Int
    public var skips: [PlaceSkip]
    /// Windows left alone because they are minimised, hidden, full screen or on another desktop. Not part of `total`.
    public var away: Int
    /// When the desk that was restored is from (see `DeskTime`).
    public var from: String?
    public var oldest: Oldest?
    /// A window refused its place, and the next Restore My Desk tries the same desk again.
    public var triesAgain = false

    public init(subject: Subject, moved: Int, settled: Int, skips: [PlaceSkip], away: Int = 0, from: String? = nil,
                oldest: Oldest? = nil) {
        self.subject = subject
        self.moved = moved
        self.settled = settled
        self.skips = skips
        self.away = away
        self.from = from
        self.oldest = oldest
    }

    public var placed: Int { moved + settled }
    public var total: Int { placed + skips.count }

    /// "Desk from 9:40 am: 7 of 8 windows back in place", without the reasons.
    public var headline: String {
        let text = result
        if oldest != nil { return text }
        switch subject {
        case .layout(let name): return "\(name): \(text)"
        case .desk: return from.map { "Desk from \($0): \(text)" } ?? text.prefix(1).uppercased() + text.dropFirst()
        }
    }

    private var result: String {
        let isDesk = subject == .desk
        func windows(_ count: Int) -> String {
            skips.isEmpty ? (total == 1 ? "1 window" : "\(total) windows") : "\(count) of \(total) \(total == 1 ? "window" : "windows")"
        }
        switch oldest {
        case .inPlace?: return "Already at the oldest desk Tessera remembers\(from.map { ", from \($0)" } ?? "")"
        case .notReached?: return from.map { "No desk older than the one from \($0)" } ?? "No older desk to go back to"
        case nil: break
        }
        if total == 0 { return away > 0 ? "nothing to restore on this desktop" : isDesk ? "nothing to restore" : "no windows to move" }
        if moved > 0 { return "\(windows(placed)) \(isDesk ? "back in place" : "in place")" }
        if skips.isEmpty { return "everything is already in place" }
        return settled > 0 ? "nothing moved, \(windows(settled)) already in place" : "nothing moved"
    }

    /// What fits on the message's one line.
    static let messageLimit = 84

    /// The short message. One or two reasons fit; more are listed in What Just Happened?.
    public func message(appName: (String) -> String) -> String {
        guard !skips.isEmpty else { return headline }
        let reasons = reasons(appName: appName)
        let short = "\(headline) · \(skips.count) skipped"
        let full = "\(short): \(reasons.joined(separator: ", "))"
        return reasons.count <= 2 && full.count <= Self.messageLimit ? full : short
    }

    /// One phrase for each different reason, in the order the windows were remembered.
    public func reasons(appName: (String) -> String) -> [String] {
        var seen = Set<PlaceSkip>()
        return skips.filter { seen.insert($0).inserted }.map { skip in
            let app = appName(skip.bundleID)
            return switch skip {
            case .notOpen: "\(app) isn’t open"
            case .noWindow: "\(app) has no window here"
            case .fewerWindows: "\(app) has fewer windows here"
            case .displayMissing: "\(app)’s display isn’t connected"
            case .unsure: "can’t tell \(app)’s windows apart"
            case .refused: "\(app) wouldn’t move"
            case .held: "\(app) was being moved"
            }
        }
    }
}
