/// A Ring's grid is a snapshot. Only an apply can turn its changed counts into saved overrides.
public struct RingColumnDraft: Sendable {
    private let original: [DisplayContext]
    public private(set) var displays: [DisplayContext]

    public init(displays: [DisplayContext]) {
        self.original = displays
        self.displays = displays
    }

    @discardableResult
    public mutating func step(_ delta: Int, on id: DisplayID) -> Bool {
        guard !id.hasTransientStorageKey, let index = displays.firstIndex(where: { $0.id == id }) else { return false }
        let display = displays[index]
        let columns = ColumnChange.delta(delta).resolved(from: display.profile.columns,
                                                        within: display.range.minCols...display.range.maxCols)
        guard columns != display.profile.columns else { return false }
        var profile = display.profile
        profile.columns = columns
        displays[index] = DisplayContext(id: id, frame: display.frame, visibleFrame: display.visibleFrame,
                                         range: display.range, profile: profile)
        return true
    }

    public var changedDisplays: Set<String> {
        Set(zip(original, displays).compactMap { before, after in
            before.profile.columns == after.profile.columns ? nil : after.id.storageKey
        })
    }

    public func applying(to overrides: [String: DisplayProfile]) -> [String: DisplayProfile] {
        var overrides = overrides
        for (before, after) in zip(original, displays) where before.profile.columns != after.profile.columns {
            let key = after.id.storageKey
            var profile = overrides[key] ?? after.profile
            profile.columns = after.profile.columns
            profile.isUserOverride = true
            overrides[key] = profile
        }
        return overrides
    }
}
