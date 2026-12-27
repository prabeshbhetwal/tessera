import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// App names and icons by bundle ID. Launch Services answers are cached, and the cache is dropped whenever an
/// app launches or quits, and when Tessera becomes active again, which covers installing, updating or removing
/// an app in the Finder or an installer. Views reading it observe `revision`, so a mounted row looks its app up
/// again after the cache is dropped. Without polling, a change made while Tessera stays active shows on the next
/// launch, quit or reactivation.
@MainActor
@Observable
final class AppInfoCache {
    private static let shared = AppInfoCache()
    private(set) var revision = 0
    @ObservationIgnored private var urls: [String: URL?] = [:]
    @ObservationIgnored private var names: [String: String] = [:]
    @ObservationIgnored private var icons: [String: NSImage] = [:]
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    static var revision: Int { shared.revision }

    static func name(for bundleID: String) -> String { shared.name(for: bundleID) }

    /// Nil when no app with this bundle ID is installed.
    static func icon(for bundleID: String) -> NSImage? { shared.icon(for: bundleID) }

    /// Drops every answer, for when apps were installed, updated or removed.
    static func invalidate() {
        shared.urls = [:]; shared.names = [:]; shared.icons = [:]
        shared.revision &+= 1
    }

    private func name(for bundleID: String) -> String {
        _ = revision
        if let name = names[bundleID] { return name }
        // Finder's display name keeps ".app" when the user shows extensions; the app's name doesn't include it.
        let name = url(for: bundleID).map { url -> String in
            let shown = FileManager.default.displayName(atPath: url.path)
            return shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
        } ?? bundleID
        names[bundleID] = name
        return name
    }

    private func icon(for bundleID: String) -> NSImage? {
        _ = revision
        if let icon = icons[bundleID] { return icon }
        guard let url = url(for: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icons[bundleID] = icon
        return icon
    }

    private func url(for bundleID: String) -> URL? {
        observeOnce()
        if let cached = urls[bundleID] { return cached }
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        urls[bundleID] = url
        return url
    }

    private func observeOnce() {
        guard observers.isEmpty else { return }
        let centre = NSWorkspace.shared.notificationCenter
        observers = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification].map {
            centre.addObserver(forName: $0, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AppInfoCache.invalidate() }
            }
        }
        // Returning to Settings: drop only answers already given, so activating with nothing looked up redraws nothing.
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { if !AppInfoCache.shared.urls.isEmpty { AppInfoCache.invalidate() } }
        })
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
        // The cache's revision is part of the identity: a dropped cache looks the app up again.
        .task(id: "\(bundleID)#\(AppInfoCache.revision)") {
            icon = AppInfoCache.icon(for: bundleID)
            looked = true
        }
    }
}
