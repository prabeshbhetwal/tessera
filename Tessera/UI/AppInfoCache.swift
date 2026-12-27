import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// App names and icons by bundle ID. Launch Services answers are cached, and the cache is dropped whenever an
/// app launches or quits, which is when an install, update or removal shows.
@MainActor
enum AppInfoCache {
    private static var urls: [String: URL?] = [:]
    private static var names: [String: String] = [:]
    private static var icons: [String: NSImage] = [:]
    private static var observers: [NSObjectProtocol] = []

    static func name(for bundleID: String) -> String {
        if let name = names[bundleID] { return name }
        // Finder's display name keeps ".app" when the user shows extensions; the app's name doesn't include it.
        let name = url(for: bundleID).map { url -> String in
            let shown = FileManager.default.displayName(atPath: url.path)
            return shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
        } ?? bundleID
        names[bundleID] = name
        return name
    }

    /// Nil when no app with this bundle ID is installed.
    static func icon(for bundleID: String) -> NSImage? {
        if let icon = icons[bundleID] { return icon }
        guard let url = url(for: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icons[bundleID] = icon
        return icon
    }

    private static func url(for bundleID: String) -> URL? {
        observeOnce()
        if let cached = urls[bundleID] { return cached }
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        urls[bundleID] = url
        return url
    }

    private static func observeOnce() {
        guard observers.isEmpty else { return }
        let centre = NSWorkspace.shared.notificationCenter
        observers = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification].map {
            centre.addObserver(forName: $0, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { urls = [:]; names = [:]; icons = [:] }
            }
        }
    }
}

/// An installed app's icon, looked up after the row first appears rather than while SwiftUI builds it.
struct CachedAppIcon: View {
    let bundleID: String
    var size: CGFloat = 24
    /// For an app that isn't installed: the system's generic app icon, or else the dashed app symbol.
    var genericFallback = false
    private static let genericIcon = NSWorkspace.shared.icon(for: .application)
    @State private var icon: NSImage?
    @State private var looked = false

    var body: some View {
        Group {
            if let image = icon ?? (genericFallback && looked ? Self.genericIcon : nil) {
                Image(nsImage: image).resizable()
            } else if looked {
                Image(systemName: "app.dashed")
            } else {
                Color.clear
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: bundleID) {
            icon = AppInfoCache.icon(for: bundleID)
            looked = true
        }
    }
}
