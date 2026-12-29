/// What is known about where a window stands after a swap that didn't go through.
public enum SwapPosition: Equatable, Sendable {
    /// Where it was before the drag.
    case back
    /// Somewhere else.
    case elsewhere
    /// Its app didn't say.
    case unknown
}

public enum SwapReport {
    /// "Couldn’t swap A and B: …", saying only what was checked: that all are back, which aren't, which couldn't be read.
    public static func message(_ app: String, _ other: String, reason: String, windows: [(name: String, position: SwapPosition)]) -> String {
        let head = "Couldn’t swap \(app) and \(other): \(reason)"
        guard !windows.isEmpty else { return head }
        if windows.allSatisfy({ $0.position == .back }) {
            return head + (windows.count == 2 ? ", so both are back where they were" : ", so all \(windows.count) are back where they were")
        }
        func names(_ position: SwapPosition) -> String {
            let found = windows.filter { $0.position == position }.map(\.name)
            return found.count > 2 ? found.dropLast().joined(separator: ", ") + " and " + found[found.count - 1]
                : found.joined(separator: " and ")
        }
        var notes: [String] = []
        if windows.contains(where: { $0.position == .elsewhere }) { notes.append("\(names(.elsewhere)) isn’t back where it was") }
        if windows.contains(where: { $0.position == .unknown }) { notes.append("Tessera couldn’t check where \(names(.unknown)) is") }
        return head + ". " + notes.joined(separator: ", and ").prefix(1).uppercased() + notes.joined(separator: ", and ").dropFirst()
    }
}
