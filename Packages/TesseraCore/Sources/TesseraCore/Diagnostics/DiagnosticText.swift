import Foundation

/// Removes what could identify someone from text Tessera didn't write, such as the message macOS records with a crash.
public enum DiagnosticText {
    static let limit = 300

    /// The message with quoted text, links, email addresses and file paths taken out, cut to a short length.
    /// Quotes go first, so a path with spaces inside them leaves nothing behind.
    public static func redacted(_ text: String) -> String {
        var result = text
        for (pattern, replacement) in replacements {
            result = result.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return result.count > limit ? String(result.prefix(limit)) + "…" : result
    }

    /// Just the file's name: the folders above it can hold the account name.
    public static func fileName(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? ""
    }

    /// An error domain or similar name, or "other" when it holds anything a name wouldn't.
    public static func identifier(_ text: String) -> String {
        text.range(of: "^[A-Za-z0-9._-]{1,80}$", options: .regularExpression) == nil ? "other" : text
    }

    private static let replacements: [(String, String)] = [
        ("“[^”]*”?|\"[^\"]*\"?|‘[^’]*’|`[^`]*`|(?<![A-Za-z0-9])'[^']*'", "<text>"),
        ("[A-Za-z][A-Za-z0-9+.-]*://\\S+", "<link>"),
        ("[^\\s@<>]+@[^\\s@<>]+\\.[^\\s@<>]+", "<email>"),
        // To the end of the line: a folder's name can hold spaces, so where a path stops can't be told.
        ("(?<![A-Za-z0-9_])~?/(?:Users|Volumes|private|var|tmp|Library|Applications|System|opt|home)\\b[^\\n]*", "<path>"),
        ("~/[^\\n]*", "<path>"),
    ]
}
