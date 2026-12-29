import Foundation

/// When a remembered desk is from, as briefly as it can be said: "9:40 am", "Mon 9:40 am" or "12 Dec, 9:40 am".
public enum DeskTime {
    public static func text(_ date: Date, now: Date = Date(), locale: Locale = .current,
                            timeZone: TimeZone = .current) -> String {
        func format(_ template: String) -> String {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.setLocalizedDateFormatFromTemplate(template)
            // macOS puts a narrow space before "am", which other fonts and a search don't match.
            return formatter.string(from: date).replacingOccurrences(of: "\u{202F}", with: " ")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day
        let time = format("jmm")
        switch days ?? 0 {
        case 0: return time
        case 1...6: return "\(format("EEE")) \(time)"
        default: return "\(format("dMMM")), \(time)"
        }
    }
}
