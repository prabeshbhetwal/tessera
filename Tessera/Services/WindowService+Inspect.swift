import AppKit
import ApplicationServices
import TesseraCore

struct ScannedWindow: Sendable {
    let window: WindowRef
    let frame: CGRect
    let resizable: Bool
    let canZoom: Bool
}

/// What one window of an app that answered turned out to be. A window that can't be read is not the same as one that
/// isn't for tiling: it may well be there, so the read is incomplete.
enum WindowInspection: Sendable {
    /// A standard window on the display; `resizable` says whether it can be tiled or only covers others.
    case eligible(ScannedWindow)
    case ineligible(CGWindowID?)
    /// Its app didn't answer for it. `cover` still hides what is behind it when its frame is known.
    case unreadable(CGWindowID?, cover: ScannedWindow? = nil)

    static let minimumSize = CGSize(width: 120, height: 80)

    /// Filter invisible helper surfaces before asking AX. Missing dimensions are
    /// inconclusive, so those windows still get an inspection.
    static func mayBeVisible(_ row: [String: Any], bounds: CGRect?) -> Bool {
        if let alpha = row[kCGWindowAlpha as String] as? Double, alpha <= 0 { return false }
        guard let bounds else { return true }
        return bounds.width >= minimumSize.width && bounds.height >= minimumSize.height
    }

    var scanned: ScannedWindow? {
        switch self {
        case let .eligible(window): window
        case let .unreadable(_, cover): cover
        case .ineligible: nil
        }
    }

    private var id: CGWindowID? {
        switch self {
        case let .eligible(window): window.window.windowID
        case let .ineligible(id), let .unreadable(id, _): id
        }
    }

    enum Reading: Equatable { case standard(CGRect), ineligible, unreadable }

    /// Whether a window's attributes make it one for tiling, before its position and size limits are looked at.
    /// `snapshot` is nil when none could be read: a window that is gone, or an app that isn't answering.
    static func reading(_ snapshot: AX.WindowSnapshot?, stillExists: () -> Bool) -> Reading {
        guard let snapshot else { return stillExists() ? .unreadable : .ineligible }
        // A full-screen window has a Space of its own: tiling or a split must not pull it out.
        guard !snapshot.minimized, !snapshot.fullScreen else { return .ineligible }
        guard snapshot.subrole == kAXStandardWindowSubrole || snapshot.unanswered.contains(kAXSubroleAttribute) else { return .ineligible }
        guard let bounds = snapshot.frame else { return .unreadable }
        guard bounds.width >= minimumSize.width, bounds.height >= minimumSize.height else { return .ineligible }
        // One "no" settles it, but only a complete set of answers makes a "yes". The zoom button is asked for later.
        return snapshot.unanswered.subtracting([kAXZoomButtonAttribute]).isEmpty ? .standard(bounds) : .unreadable
    }

    /// Frames of an app's windows on the display (`here`, from Core Graphics) that couldn't be read. An element without
    /// a window ID counts only while the app has a window there that no other element accounts for.
    static func unreadFrames(_ inspected: [WindowInspection], here: [CGWindowID: CGRect]) -> [CGRect] {
        let here = here.filter { $0.value.width >= minimumSize.width && $0.value.height >= minimumSize.height }
        var unread: [CGRect] = [], unidentified = 0
        for case let .unreadable(id, _) in inspected {
            if let id { if let frame = here[id] { unread.append(frame) } } else { unidentified += 1 }
        }
        let accounted = Set(inspected.compactMap(\.id))
        return unread + here.filter { !accounted.contains($0.key) }.sorted { $0.key < $1.key }.prefix(unidentified).map(\.value)
    }
}

extension WindowService {
    static func inspectWindow(
        _ element: AXUIElement, pid: pid_t, bundleID: String?, knownID: CGWindowID? = nil,
        allowedIDs: Set<CGWindowID>? = nil, display: CGRect, primaryHeight: CGFloat, requireZoomable: Bool
    ) -> WindowInspection {
        AXUIElementSetMessagingTimeout(element, Self.timeout)
        guard let id = knownID ?? SPI.windowID(of: element) else {
            return AX.isValid(element) ? .unreadable(nil) : .ineligible(nil)
        }
        guard allowedIDs.map({ $0.contains(id) }) ?? true else { return .ineligible(id) }
        let snapshot = AX.windowSnapshot(element)
        let bounds: CGRect
        switch WindowInspection.reading(snapshot, stillExists: { AX.isValid(element) }) {
        case .ineligible: return .ineligible(id)
        case .unreadable: return .unreadable(id)
        case let .standard(frame): bounds = frame
        }
        let frame = CoordinateSpace.fromAX(bounds, primaryHeight: primaryHeight)
        guard display.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return .ineligible(id) }
        // A window Tessera can't resize (Finder's error alert, an About box) is never tiled, joined or watched.
        let settable = AX.sizeSettable(element), resizable = settable == true
        if settable == false { Self.log.debug("skipped \(bundleID ?? "?", privacy: .public) window: size not settable") }
        let canZoom = requireZoomable && resizable ? AX.canZoom(snapshot, timeout: Self.timeout) : true
        let scanned = ScannedWindow(window: WindowRef(element: element, pid: pid, windowID: id, bundleID: bundleID),
                                    frame: frame, resizable: resizable, canZoom: canZoom == true)
        return settable == nil || canZoom == nil ? .unreadable(id, cover: scanned) : .eligible(scanned)
    }
}
