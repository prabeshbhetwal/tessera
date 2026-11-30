// Hosted smoke test for the real app after "tessera settings open" with Accessibility denied.
// WindowServer exposes owner, level and bounds without requesting window titles or screen pixels.
import AppKit

guard CommandLine.arguments.count == 2, let pid = Int(CommandLine.arguments[1]) else { exit(2) }
let deadline = Date(timeIntervalSinceNow: 5)
repeat {
    let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] ?? []
    if rows.contains(where: { row in
        guard row[kCGWindowOwnerPID as String] as? Int == pid,
              row[kCGWindowLayer as String] as? Int == NSWindow.Level.floating.rawValue,
              let bounds = row[kCGWindowBounds as String] as? [String: Double] else { return false }
        return (bounds["Width"] ?? 0) > 300 && (bounds["Height"] ?? 0) > 300
    }) { exit(0) }
    Thread.sleep(forTimeInterval: 0.1)
} while Date() < deadline
print("The fixture app did not show its floating Settings window")
exit(1)
