/// Which optional items the menu bar menu shows. Settings… and Quit are always there.
public struct MenuBarItems: Codable, Equatable, Sendable {
    /// "Studio Display · 3 windows tiled" at the top.
    public var statusLine = true
    /// Tile every window on the display.
    public var tileAll = true
    /// Apply a named layout.
    public var layoutsSubmenu = true
    /// Put windows back where they last settled.
    public var restoreDesk = true
    /// Snap the front window to any layout.
    public var snapSubmenu = true
    /// Column count of the front window's display.
    public var columnsSubmenu = true
    /// "Don’t Tile <front app>".
    public var dontTile = true
    /// "Pause Automatic Tiling".
    public var pauseTiling = true
    /// On here, which is what a file without it had; `TesseraSettings.newInstall` starts without it, as Settings ›
    /// Shortcuts is one click away.
    public var shortcuts = true
    public var undo = true
    /// Added after `undo`: a file without it is older than Redo (`RedoDefaults`).
    public var redo = true
    /// "Check for Updates…". It still shows while an update waits, so the person can reach it.
    /// On and off as `shortcuts` is.
    public var checkForUpdates = true
    /// "Explain", which opens the help coach.
    public var explain = true
    /// Each item's hotkey at its right edge, as in any Mac menu.
    public var shortcutKeys = true

    public init() {}
}
