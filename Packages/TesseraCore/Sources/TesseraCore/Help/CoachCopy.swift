import CoreGraphics
import Foundation

/// Small wording helpers for the coach. Plain Australian English.
public enum CoachCopy {
    /// "A", "A and B", "A, B and C".
    public static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        default: names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }

    /// A command's message as a sentence: "Display or Space changed; try again.".
    public static func sentence(_ message: String) -> String {
        message.last.map { ".?!".contains($0) } ?? true ? message : message + "."
    }

    private static let named: [(value: Double, word: String)] = [
        (1.0 / 4, "a quarter"), (1.0 / 3, "a third"), (1.0 / 2, "half"),
        (2.0 / 3, "two thirds"), (3.0 / 4, "three quarters"),
    ]

    /// The nearest named fraction within 0.03, otherwise a percentage.
    public static func share(_ fraction: Double) -> String {
        if let hit = named.min(by: { abs($0.value - fraction) < abs($1.value - fraction) }),
           abs(hit.value - fraction) <= 0.03 {
            return hit.word
        }
        return "\(Int((fraction * 100).rounded()))%"
    }

    public static func equalShare(_ count: Int) -> String {
        switch count {
        case 2: "half"
        case 3: "a third"
        case 4: "a quarter"
        case 5: "a fifth"
        case 6: "a sixth"
        default: "an equal share"
        }
    }

    /// "Dia half, the others a quarter each", "a third each", or "Dia half, Claude a third, Codex 17%".
    /// Frames are in on-screen order; the axis is width, or height on a portrait display.
    public static func shares(apps: [String], frames: [CGRect], usable: CGRect, portrait: Bool) -> String {
        let total = portrait ? usable.height : usable.width
        guard total > 0, apps.count == frames.count else { return list(apps) }
        let words = frames.map { share((portrait ? $0.height : $0.width) / total) }
        if words.count >= 3, words.allSatisfy({ $0 == words[0] }) {
            return "\(words[0]) each"
        }
        if words.count >= 3, words.dropFirst().allSatisfy({ $0 == words[1] }) {
            return "\(apps[0]) \(words[0]), the others \(words[1]) each"
        }
        return zip(apps, words).map { "\($0) \($1)" }.joined(separator: ", ")
    }

    /// "half of CHG90’s width", "half of the width and half of the height of CHG90", or "all of CHG90".
    public static func placement(_ frame: CGRect, usable: CGRect, display: String) -> String {
        guard usable.width > 0, usable.height > 0 else { return "part of \(display)" }
        let width = frame.width / usable.width, height = frame.height / usable.height
        return switch (width >= 0.97, height >= 0.97) {
        case (true, true): "all of \(display)"
        case (false, true): "\(share(width)) of \(display)’s width"
        case (true, false): "\(share(height)) of \(display)’s height"
        case (false, false): "\(share(width)) of the width and \(share(height)) of the height of \(display)"
        }
    }

    /// How long ago something happened: "Just now", "5 minutes ago", "2 hours ago".
    public static func age(of date: Date, now: Date = Date()) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        func ago(_ count: Int, _ unit: String) -> String { "\(count) \(unit)\(count == 1 ? "" : "s") ago" }
        return switch minutes {
        case ..<1: "Just now"
        case ..<60: ago(minutes, "minute")
        case ..<1440: ago(minutes / 60, "hour")
        default: ago(minutes / 1440, "day")
        }
    }

    private static let shortMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// "7 Nov", in the current time zone unless given another.
    public static func day(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.day, .month], from: date)
        let day = components.day ?? 1
        let monthIndex = (components.month ?? 1) - 1
        let month = shortMonths.indices.contains(monthIndex) ? shortMonths[monthIndex] : ""
        return "\(day) \(month)"
    }
}
