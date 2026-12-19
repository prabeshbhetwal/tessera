public extension TesseraSettings {
    func soloLayout(on display: DisplayContext) -> SoloLayout? {
        display.id.hasTransientStorageKey ? nil : soloLayouts?[display.id.storageKey]
    }

    mutating func setSoloLayout(_ layout: SoloLayout, on display: DisplayContext) {
        guard !display.id.hasTransientStorageKey else { return }
        var all = soloLayouts ?? [:]
        all[display.id.storageKey] = layout == SoloLayout() ? nil : layout
        soloLayouts = all.isEmpty ? nil : all
    }
}
