/// What applying a layout or restoring the desk did, and how Tessera says it.
public struct ArrangeReport: Equatable, Sendable {
    public enum Subject: Equatable, Sendable {
        case layout(String)
        case desk
    }

    public var subject: Subject
    public var moved: Int
    /// Windows that were already in place.
    public var settled: Int
    public var skips: [PlaceSkip]
    /// Windows left alone because they are minimised, hidden, full screen or on another desktop. Not part of `total`.
    public var away: Int

    public init(subject: Subject, moved: Int, settled: Int, skips: [PlaceSkip], away: Int = 0) {
        self.subject = subject
        self.moved = moved
        self.settled = settled
        self.skips = skips
        self.away = away
    }

    public var placed: Int { moved + settled }
    public var total: Int { placed + skips.count }

    /// "7 of 8 windows back in place", without the reasons.
    public var headline: String {
        let place = subject == .desk ? "back in place" : "in place"
        let prefix: String
        if case .layout(let name) = subject { prefix = name + ": " } else { prefix = "" }
        if total == 0, away > 0 { return "Nothing to restore on this desktop" }
        if total == 0 { return prefix + (subject == .desk ? "Nothing to restore" : "no windows to move") }
        if moved == 0, skips.isEmpty {
            return subject == .desk ? "Everything is already in place" : prefix + "everything is already in place"
        }
        if placed == 0 { return prefix + (subject == .desk ? "No windows to put back" : "no windows to move") }
        let count = skips.isEmpty ? "\(total)" : "\(placed) of \(total)"
        return prefix + "\(count) \(total == 1 ? "window" : "windows") \(place)"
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
            }
        }
    }
}
