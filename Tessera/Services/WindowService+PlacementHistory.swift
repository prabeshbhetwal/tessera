import AppKit
import CoreGraphics
import TesseraCore

extension WindowService {
    /// True for minimisation, false for destruction, nil while still live or intentionally hidden.
    func removalKind(of window: WindowRef) -> Bool? {
        if let removalOverride { return removalOverride(window) }
        guard let app = NSRunningApplication(processIdentifier: window.pid), !app.isTerminated else {
            if let id = window.windowID { orderedOut.removeValue(forKey: id) }
            return false
        }
        if let id = window.windowID, orderedOut[id] != nil { return false }
        guard !app.isHidden else { return nil }
        AXUIElementSetMessagingTimeout(window.element, 0.3)
        if AX.bool(window.element, kAXMinimizedAttribute) == true { return true }
        return AX.isValid(window.element) ? nil : false
    }

    /// True when the window is off screen now and its app no longer lists it although its element still answers:
    /// closed by ordering out (Slack, WhatsApp). The caller marks it (`markOrderedOut`) once its own checks stand.
    func isOrderedOut(_ window: WindowRef) -> Bool { Self.isOrderedOut(window, rows: windowRows, facts: facts) }

    private static func isOrderedOut(_ window: WindowRef, rows: @Sendable () -> [[String: Any]], facts: WindowFacts) -> Bool {
        guard let id = window.windowID else { return false }
        let onScreen = rows()
        guard !onScreen.isEmpty, !onScreen.contains(where: { $0[kCGWindowNumber as String] as? CGWindowID == id }) else { return false }
        // A listed window whose ID can't be read may be this one: no answer, not "closed".
        guard let ids = facts.listedWindows(window.pid) else { return false }
        return !ids.contains(nil) && !ids.contains(id)
    }

    /// Closed by ordering out, for a caller that asks once and watches no Space. An app doesn't list its windows on other
    /// desktops either, but those belong to one; minimised windows stay listed, and a hidden app's are only hidden.
    static func isPutAway(_ window: WindowRef, rows: @Sendable () -> [[String: Any]], facts: WindowFacts) -> Bool {
        guard let id = window.windowID, facts.isOnADesktop(id) == false, !facts.isHidden(window.pid) else { return false }
        return isOrderedOut(window, rows: rows, facts: facts)
    }

    func isPutAway(_ window: WindowRef) -> Bool {
        Self.isPutAway(window, rows: windowRows, facts: facts)
    }

    /// `removalKind` answers closed for these until a scan started after this mark sees them on screen again or their app quits.
    func markOrderedOut(_ ids: [CGWindowID]) {
        guard !ids.isEmpty else { return }
        orderedOutGeneration += 1
        let generation = orderedOutGeneration
        for id in ids { orderedOut[id] = generation }
    }

    /// A close can arrive before a watch's delayed baseline refresh. Keep verified writes available for that gap.
    /// Every move ends here, whoever asked for it, so this is also where `moves` counts them.
    func rememberPlacement(_ frame: CGRect, of window: WindowRef, from old: CGRect?) {
        if old.map({ !Self.near($0, frame) }) ?? true, WindowMutationScope.placed?.isRestoring != true { moves.add() }
        // The move's own ticket: a fresh capture is a WindowServer round trip per window, and maps onto a newer layout.
        let topology = (WindowMutationScope.ticket ?? mutationContext.capture()).topology
        placements[Self.key(for: window)] = (topology.placement(frame), .now)
        if placements.count > 500, let oldest = placements.min(by: { $0.value.at < $1.value.at })?.key {
            placements[oldest] = nil
        }
    }

    func placement(of window: WindowRef, after baseline: ContinuousClock.Instant, primaryHeight: CGFloat) -> CGRect? {
        guard let entry = placements[Self.key(for: window)], entry.at > baseline else { return nil }
        let frame = entry.placement.resolved(in: (WindowMutationScope.ticket ?? mutationContext.capture()).topology.recoveryDisplays)
        return CoordinateSpace.fromAX(frame, primaryHeight: primaryHeight)
    }
}
