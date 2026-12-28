/// Pure operations on the list of remembered splits. Order is oldest first, newest last.
public enum SplitMemory {
    public static let capacity = 50

    public static func lookup(_ key: SplitKey, in splits: [LearnedSplit]) -> LearnedSplit? {
        guard !DisplayID.isTransientStorageKey(key.display) else { return nil }
        return splits.first { $0.key == key }
    }

    /// Replaces any entry with the same key (a pinned one stays pinned), appends `split` as the newest, and drops the
    /// oldest that isn't pinned beyond `capacity`. With every place pinned, a new split isn't stored.
    public static func upsert(_ split: LearnedSplit, into splits: [LearnedSplit]) -> [LearnedSplit] {
        guard !DisplayID.isTransientStorageKey(split.key.display) else { return splits }
        var split = split
        if lookup(split.key, in: splits)?.pinned == true { split.pinned = true }
        let others = forget(split.key, in: splits)
        guard others.filter({ $0.pinned == true }).count < capacity else { return splits }
        return retained(others + [split]) { $0.pinned == true }
    }

    /// `items`, oldest first, cut to `capacity`: the oldest that aren't pinned go first.
    static func retained<Item>(_ items: [Item], pinned: (Item) -> Bool) -> [Item] {
        var excess = items.count - capacity
        guard excess > 0 else { return items }
        let kept = items.filter { item in
            guard excess > 0, !pinned(item) else { return true }
            excess -= 1
            return false
        }
        return Array(kept.suffix(capacity))
    }

    /// Promotes an existing entry to newest (most recently used) without altering its slots or timestamp.
    public static func touch(_ key: SplitKey, in splits: [LearnedSplit]) -> [LearnedSplit] {
        guard !DisplayID.isTransientStorageKey(key.display),
              let index = splits.firstIndex(where: { $0.key == key }),
              index != splits.count - 1 else { return splits }
        var updated = splits
        let entry = updated.remove(at: index)
        updated.append(entry)
        return updated
    }

    public static func forget(_ key: SplitKey, in splits: [LearnedSplit]) -> [LearnedSplit] {
        splits.filter { $0.key != key }
    }

    /// Forgets `key`, then re-inserts `previous` when present. `previous.updated` is kept as stored.
    public static func restore(_ previous: LearnedSplit?, for key: SplitKey, in splits: [LearnedSplit]) -> [LearnedSplit] {
        let remaining = forget(key, in: splits)
        guard let previous else { return remaining }
        return upsert(previous, into: remaining)
    }
}
