/// Which optional items the menu bar menu shows. Settings… and Quit are always there.
public struct MenuBarItems: Codable, Equatable, Sendable {
    /// "Studio Display · 3 windows tiled" at the top.
    public var statusLine = true
    /// Tile every window on the display.
    public var tileAll = true
    /// Snap the front window to any layout.
    public var snapSubmenu = true
    /// Column count of the front window's display.
    public var columnsSubmenu = true
    /// "Don’t Tile <front app>".
    public var dontTile = true
    /// "Pause Automatic Tiling".
    public var pauseTiling = true
    /// Off for new installs: Settings › Shortcuts is one click away. A saved choice is kept.
    public var shortcuts = false
    public var undo = true
    /// "Check for Updates…". It still shows while an update waits, so the person can reach it.
    /// Off for new installs, as `shortcuts` is.
    public var checkForUpdates = false
    /// "Explain", which opens the help coach.
    public var explain = true
    /// Each item's hotkey at its right edge, as in any Mac menu.
    public var shortcutKeys = true

    public init() {}
}
