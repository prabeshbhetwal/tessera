public extension TesseraSettings {
    func soloLayout(on display: DisplayContext) -> SoloLayout? {
        display.id.hasTransientStorageKey ? nil : soloLayouts?[display.id.storageKey]
    }

    mutating func setSoloLayout(_ layout: SoloLayout, on display: DisplayContext, preserving keptKey: String? = nil) {
        guard !display.id.hasTransientStorageKey else { return }
        let key = display.id.storageKey
        let previous = soloLayouts?[key]
        var bounded = layout
        var preservedApps: Set<String> = []
        var preservedKeepApps: Set<String> = []
        if let previous {
            for (app, rect) in layout.apps where previous.apps[app] != rect {
                preservedApps.insert(app)
            }
            preservedKeepApps = layout.keepApps.subtracting(previous.keepApps)
        }
        bounded.enforceCapacity(preservingApps: preservedApps,
                                preservingKeepApps: preservedKeepApps,
                                priorityKey: keptKey)
        var all = soloLayouts ?? [:]
        all[key] = bounded == SoloLayout() ? nil : bounded
        soloLayouts = all.isEmpty ? nil : all
    }
}
