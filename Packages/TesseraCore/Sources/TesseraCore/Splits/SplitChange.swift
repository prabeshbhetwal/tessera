/// One edit a command made to the remembered splits, kept with the command's undo step so Undo can take it back
/// (and a later Redo can apply `after` again).
public struct SplitChange: Equatable, Sendable {
    public let key: SplitKey
    /// The split before and after the edit; nil when there was none.
    public let before: LearnedSplit?
    public let after: LearnedSplit?

    public init(key: SplitKey, before: LearnedSplit?, after: LearnedSplit?) {
        self.key = key
        self.before = before
        self.after = after
    }

    /// `splits` without this edit. Nil when a newer edit has replaced it, so there is nothing of it left to take back.
    public func reverted(in splits: [LearnedSplit]) -> [LearnedSplit]? {
        guard SplitMemory.lookup(key, in: splits) == after else { return nil }
        return SplitMemory.restore(before, for: key, in: splits)
    }
}
