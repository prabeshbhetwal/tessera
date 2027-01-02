import Foundation

/// Names that are safe to report. Free text never is, so nothing here tries to clean it.
public enum DiagnosticText {
    /// Just the file's name: the folders above it can hold the account name.
    public static func fileName(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? ""
    }

    /// An error domain or similar name, or "other" when it holds anything a name wouldn't.
    public static func identifier(_ text: String) -> String {
        text.range(of: "^[A-Za-z0-9._-]{1,80}$", options: .regularExpression) == nil ? "other" : text
    }
}
