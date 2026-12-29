/// The setup question "Should Tessera tidy up for you?", in terms of the settings that already answer it: making room
/// for a new window and filling the gap a closed one leaves.
public enum TidyChoice: CaseIterable, Sendable {
    /// Windows stay put until the person moves them.
    case onlyWhenAsked
    /// Opening an app makes the others give it room.
    case automatic
}

extension TesseraSettings {
    /// How Tessera behaves now, or nil for a mix neither choice describes. With learning off neither behaviour runs.
    public var tidyChoice: TidyChoice? {
        switch (learnSplits && splitTilesNewWindow, learnSplits && splitFillsClosedGap) {
        case (false, false): .onlyWhenAsked
        case (true, true): .automatic
        default: nil
        }
    }

    /// Writes only when `choice` differs from how Tessera behaves now, so confirming it changes nothing.
    public mutating func choose(_ choice: TidyChoice) {
        guard tidyChoice != choice else { return }
        let automatic = choice == .automatic
        splitTilesNewWindow = automatic
        splitFillsClosedGap = automatic
        if automatic { learnSplits = true }
    }

    /// Defaults for a Mac that has never run Tessera: nothing rearranges by itself until setup has asked, and the menu
    /// is short. Anyone who used Tessera before gets `defaults`, which keep what they had.
    public static var newInstall: TesseraSettings {
        var settings = TesseraSettings.defaults
        settings.choose(.onlyWhenAsked)
        settings.menuBarItems.shortcuts = false
        settings.menuBarItems.checkForUpdates = false
        return settings
    }
}
