extension SettingsSearch {
    /// Optimal string alignment distance: insertions, deletions, substitutions and adjacent swaps.
    static func distance(_ a: String, _ b: String) -> Int {
        let s = Array(a), t = Array(b)
        return distance(s, t, limit: max(s.count, t.count))
    }

    /// As `distance`, but stops once every alignment exceeds `limit`, returning `limit + 1`.
    static func distance(_ s: [Character], _ t: [Character], limit: Int) -> Int {
        if s.isEmpty || t.isEmpty { return min(max(s.count, t.count), limit + 1) }
        if abs(s.count - t.count) > limit { return limit + 1 }
        // Three rolling rows: the one before last is needed for adjacent swaps.
        var older = [Int](repeating: 0, count: t.count + 1)
        var previous = Array(0...t.count)
        var current = [Int](repeating: 0, count: t.count + 1)
        var previousMinimum = 0
        for i in 1...s.count {
            current[0] = i
            var rowMinimum = i
            for j in 1...t.count {
                let cost = s[i - 1] == t[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                if i > 1, j > 1, s[i - 1] == t[j - 2], s[i - 2] == t[j - 1] { current[j] = min(current[j], older[j - 2] + 1) }
                rowMinimum = min(rowMinimum, current[j])
            }
            // Every alignment passes through this row, or jumps over it from the last one by a swap costing 1.
            if rowMinimum > limit, previousMinimum + 1 > limit { return limit + 1 }
            previousMinimum = rowMinimum
            (older, previous, current) = (previous, current, older)
        }
        return min(previous[t.count], limit + 1)
    }
}
