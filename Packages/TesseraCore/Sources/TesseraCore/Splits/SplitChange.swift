/// One edit a command made to the remembered splits, kept with the command's undo step so Undo can take it back
/// (and a later Redo can make it again: see `reversed`).
public struct SplitChange: Equatable, Sendable {
    public let key: SplitKey
    /// The split before and after the edit; nil when there was none.
    public let before: LearnedSplit?
    public let after: LearnedSplit?
    /// The oldest splits, dropped to make room for `after`.
    public let evicted: [LearnedSplit]

    public init(key: SplitKey, before: LearnedSplit?, after: LearnedSplit?, evicted: [LearnedSplit] = []) {
        self.key = key
        self.before = before
        self.after = after
        self.evicted = evicted
    }

    /// Saves `split` into `splits`, with the record that takes it back.
    public static func saving(_ split: LearnedSplit, into splits: [LearnedSplit]) -> (splits: [LearnedSplit], change: SplitChange) {
        let saved = SplitMemory.upsert(split, into: splits)
        let evicted = splits.filter { old in !saved.contains { $0.key == old.key } }
        return (saved, SplitChange(key: split.key, before: SplitMemory.lookup(split.key, in: splits), after: SplitMemory.lookup(split.key, in: saved),
                                   evicted: evicted))
    }

    /// `splits` without this edit. Nil when a newer edit has replaced it, so there is nothing of it left to take back.
    public func reverted(in splits: [LearnedSplit]) -> [LearnedSplit]? {
        guard SplitMemory.lookup(key, in: splits) == after else { return nil }
        let restored = SplitMemory.restore(before, for: key, in: splits)
        // Back in front, as the oldest, but never at the cost of a split saved since.
        let missing = evicted.filter { old in !restored.contains { $0.key == old.key } }
        return missing.suffix(max(0, SplitMemory.capacity - restored.count)) + restored
    }
    /// `splits` without this edit, and the edit that makes it again. Nil as for `reverted`.
    public func reversed(in splits: [LearnedSplit]) -> (splits: [LearnedSplit], again: SplitChange)? {
        guard let without = reverted(in: splits) else { return nil }
        let dropped = splits.filter { old in old.key != key && !without.contains { $0.key == old.key } }
        return (without, SplitChange(key: key, before: after, after: SplitMemory.lookup(key, in: without), evicted: dropped))
    }
}
