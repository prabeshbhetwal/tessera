/// Dragging a window to a screen edge or corner to place it. Off until the person turns it on.
public struct DragSnapSettings: Codable, Equatable, Sendable {
    public var enabled = false
    /// The left and right edges give halves.
    public var sides = true
    /// The corners give quarters.
    public var corners = true
    /// The top edge fills the display.
    public var top = true
    /// Seconds the pointer rests at an edge two displays share before that edge acts.
    public var sharedEdgePause = 0.5

    /// Never 0: crossing to the next display must not snap.
    public static let pauseRange = 0.2...2.0

    public init() {}
}
