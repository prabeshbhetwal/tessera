/// The tips on screen that nobody has been able to read yet. A tip counts as seen when its card closes in the ordinary
/// way, never before it appears, and not when macOS takes the card away (a Space switch, sleep, a display unplugged).
public struct TipReceipt: Equatable, Sendable {
    private var pending: Set<String> = []

    public init() {}

    public mutating func shown(_ moments: [CoachMoment]) { pending.formUnion(moments.map(\.rawValue)) }

    /// The card closed: the moments to remember as seen.
    public mutating func closed() -> Set<String> {
        defer { pending = [] }
        return pending
    }

    /// The card was taken away: its tips can come back.
    public mutating func interrupted() { pending = [] }
}
