import CoreGraphics

/// An Undo frame with the display coordinate system in which it was recorded.
public struct WindowPlacementSnapshot: Equatable, Sendable {
    public struct Display: Equatable, Sendable {
        public let key: String
        public let bounds: CGRect
        /// Usable area in AX coordinates (excluding menu bar, notch and Dock), used for title-bar recovery clamping.
        public let visibleBounds: CGRect
        /// Present only when Core Graphics identifies one physical display with this UUID.
        public let uuid: String?
        public let identityIsTransient: Bool

        public init(key: String, bounds: CGRect, visibleBounds: CGRect? = nil, uuid: String? = nil,
                    identityIsTransient: Bool = false) {
            self.key = key
            self.bounds = bounds
            self.visibleBounds = visibleBounds ?? bounds
            self.uuid = uuid
            self.identityIsTransient = identityIsTransient
        }
    }

    public let frame: CGRect
    public let display: Display?
    public init(frame: CGRect, display: Display?) { self.frame = frame; self.display = display }

    public func resolved(in displays: [Display]) -> CGRect {
        let visible = displays.map(\.visibleBounds)
        guard let display, WindowRecovery.isUsable(display.bounds),
              let destination = destination(for: display, in: displays),
              WindowRecovery.isUsable(destination.bounds) else {
            return WindowRecovery.frame(frame, displays: visible)
        }
        let old = display.bounds, new = destination.bounds
        if old == new { return WindowRecovery.frame(frame, displays: visible) }
        let xScale = new.width / old.width, yScale = new.height / old.height
        let mapped = CGRect(x: new.minX + (frame.minX - old.minX) * xScale,
                            y: new.minY + (frame.minY - old.minY) * yScale,
                            width: frame.width * xScale, height: frame.height * yScale)
        // Prefer making the title bar reachable on the physical display this frame followed.
        let targetVisible = destination.visibleBounds
        return WindowRecovery.frame(mapped, displays: [targetVisible] + visible.filter { $0 != targetVisible })
    }

    private func destination(for old: Display, in displays: [Display]) -> Display? {
        if let uuid = old.uuid {
            let physical = displays.filter { $0.uuid == uuid }
            if physical.count == 1 { return physical.first }
        }
        let exact = displays.filter { $0.key == old.key }
        guard exact.count == 1, let match = exact.first else { return nil }
        if old.uuid != nil || match.uuid != nil {
            // A legacy hardware key can reappear for the other identical screen.
            guard old.uuid == match.uuid else { return nil }
        }
        return old.identityIsTransient || match.identityIsTransient
            ? (old.bounds == match.bounds ? match : nil) : match
    }
}
