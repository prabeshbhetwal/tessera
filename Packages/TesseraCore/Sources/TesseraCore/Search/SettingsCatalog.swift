/// Every setting the Settings search can find, in sidebar order. The anchor (the title unless given) is the
/// literal the app tags that row with; `SettingsCatalogTests` checks each one is tagged in Tessera/UI.
public enum SettingsCatalog {
    public typealias E = SettingsEntry

    public static let entries: [SettingsEntry] = general + automation + ring + shortcuts + cycles + displays + splits + excludedApps
        + overlay + preview + motion + feedback + updates + about

    static let general: [E] = [
        E("general", "Startup", "Launch at login", ["start automatically open when mac starts"]),
        E("general", "Settings window", "Keep Settings on top", ["floating float pin unpin above other windows"]),
        E("general", "Settings window", "Understand searches with Apple Intelligence", anchor: "Apple Intelligence search",
          ["settings search on device model smart ai"]),
        E("general", "Menu bar", "Show the menu bar icon", ["status item top bar"]),
        E("general", "Menu bar", "Icon", ["menu bar symbol glyph picture"]),
        E("general", "Menu bar", "Show each item's shortcut", ["menu hotkey key equivalents"]),
        E("general", "Menu items", "Status line (how to snap)", ["menu hint"]),
        E("general", "Menu items", "What Just Happened?", ["menu explain last action"]),
        E("general", "Menu items", "Snap Front Window submenu", ["menu"]),
        E("general", "Menu items", "Columns submenu", ["menu"]),
        E("general", "Menu items", "Shortcuts…", ["menu item"]),
        E("general", "Menu items", "Undo Last Move", ["menu revert"]),
        E("general", "Menu items", "Check for Updates…", ["menu item"]),
        E("general", "", "Restore Defaults", ["reset general"]),
    ]

    static let excludedApps: [E] = [
        E("excludedApps", "Never auto-tile", "Never auto-tile", anchor: "Never auto-tile",
          ["wispr never auto tile untiled skip automatic tiling keep floating manual ring snap"]),
        E("excludedApps", "Ignore completely", "Excluded apps", anchor: "Apps",
          ["exclude ignore app turn off for app disable in app conflict own shortcuts add running app choose"]),
        E("excludedApps", "", "Restore Defaults", ["reset excluded apps"]),
    ]

    static let shortcuts: [E] = [
        E("shortcuts", "Hotkeys", "Use global hotkeys", ["keyboard shortcuts on"]),
        E("shortcuts", "Hotkeys", "Add Hotkey", ["hotkeys list new keyboard shortcut record bind keys"]),
        E("shortcuts", "", "Restore Defaults", ["reset shortcuts hotkeys"]),
    ]

    static let cycles: [E] = [
        E("cycles", "Cycles", "Cycles", anchor: nil, ["sequence repeat press step through layouts rotate"]),
        E("cycles", "", "Restore Defaults", ["reset cycles"]),
    ]

    static let splits: [E] = [
        E("splits", "Manual tiling", "Include covered windows when tiling",
          ["tile all windows tile evenly behind other windows overlapping fully obscured visible exposed"]),
        E("splits", "Learning and adjustment", "Learn from my adjustments", ["remember resize learned layout"]),
        E("splits", "Learning and adjustment", "Resize neighbours to fill the display", ["reflow resize other windows apps adjacent"]),
        E("splits", "Learning and adjustment", "Rebalance neighbours after snapping",
          ["ring hotkey shortcut snap corner rebalance balance empty space align neighbours"]),
        E("splits", "Learning and adjustment", "Rebalance on",
          ["snap rebalance scope tiled displays only every display untiled loose windows"]),
        E("splits", "Learning and adjustment", "Learn splits from Ring and shortcut snaps",
          ["save remember split after snap ring hotkey shortcut undo rollback"]),
        E("splits", "Closing windows", "Fill the space when a window closes", ["app closes quit empty gap fill"]),
        E("splits", "Closing windows", "When a window is minimised", ["minimise minimize dock restore retile gap empty space"]),
        E("splits", "Closing windows", "When a window closes but its app keeps running",
          ["close button red dock still running background app retile gap empty space wispr slack"]),
        E("splits", "Closing windows", "When a corner window closes",
          ["corner stacked window expand partner restore saved split empty corner"]),
        E("splits", "Opening windows", "Make room when a window opens", ["new window opens tile automatically fit in"]),
        E("splits", "Opening windows", "Make room on", ["new window which displays tiled remembered split every any display two apps equal shares empty start"]),
        E("splits", "Opening windows", "Wait before tiling a new app",
          ["delay seconds timer brief quick open wispr finder new window tile later"]),
        E("splits", "Opening windows", "When a new window won’t fit in a row",
          ["overflow keep group intact arrange in a grid minimum width system settings bounce rollback"]),
        E("splits", "Opening windows", "Snap back immediately when a layout won’t fit",
          ["instant rollback quieter snap back faster animation glide refuse undo"]),
        E("splits", "Restoring a split", "Restore last order", ["window order arrangement"]),
        E("splits", "Restoring a split", "Empty space when order changes", ["gap placement follows neighbour"]),
        E("splits", "Learned splits", "Manage learned splits", anchor: "Learned splits", ["view saved window layouts display"]),
        E("splits", "Learned splits", "Forget All…", ["clear delete learned splits manage display monitor remembered layouts"]),
        E("splits", "", "Restore Defaults", ["reset splits"]),
    ]

    static let displays: [E] = [
        E("displays", "This display", "Use Automatic", anchor: "Display profile", ["reset monitor override automatic columns spacing group tiling"]),
        E("displays", "This display", "Columns", ["column count rows how many columns grid portrait"]),
        E("displays", "This display", "Gap",
          ["space between windows tiled apps no gap touching spacing gutter remove gap"]),
        E("displays", "This display", "Padding", ["margin screen edge around border inset"]),
        E("displays", "Group tiling", "Group tiling layout", ["tile all windows evenly automatic side by side top to bottom prefer a grid stack"]),
        E("displays", "Group tiling · Advanced", "Minimum tile width", ["smallest window width group tiling"]),
        E("displays", "Group tiling · Advanced", "Minimum tile height", ["smallest window height group tiling"]),
        E("displays", "Group tiling · Advanced", "Maximum tiling columns", ["group grid max columns limit"]),
        E("displays", "Group tiling · Advanced", "Maximum tiling rows", ["group grid max rows limit"]),
        E("displays", "Group tiling · Advanced", "Full-height tile side", ["half window left right primary tall group grid"]),
        E("displays", "New displays", "Gap for new displays", anchor: "New displays gap",
          ["default space between windows other monitors"]),
        E("displays", "New displays", "Padding for new displays", anchor: "New displays padding",
          ["default margin screen edge other monitors"]),
        E("displays", "Column sizing", "Minimum column width", ["narrow smallest column"]),
        E("displays", "Column sizing", "Ideal column width", ["preferred column"]),
        E("displays", "Column sizing", "Maximum column width", ["widest column"]),
        E("displays", "Column sizing", "Minimum portrait row height", ["minimum row height shortest portrait rows"]),
        E("displays", "Column sizing", "Column limit", ["most columns maximum count"]),
        E("displays", "", "Restore Defaults", ["reset displays"]),
    ]

    static let ring: [E] = [
        E("ring", "Trigger", "Chord", ["trigger keys hold open ring modifier record activate"]),
        E("ring", "Gestures", "Directions: flick towards a layout", ["flick gesture direction"]),
        E("ring", "Gestures", "Pointing: a longer move picks a column of the grid", ["point gesture column"]),
        E("ring", "Gestures", "Click while pointing to span several columns", ["span multiple columns click"]),
        E("ring", "Gestures", "Scroll while holding to change the column count", ["scroll wheel trackpad columns"]),
        E("ring", "Gestures", "Press and release without moving to tile all windows", ["tap tile all tile evenly"]),
        E("ring", "Directions", "What each direction does", anchor: "Directions", ["wedge layout per direction assign"]),
        E("ring", "Size and zones", "Radius", ["ring size bigger smaller"]),
        E("ring", "Size and zones", "Thickness", ["ring width thick thin"]),
        E("ring", "Size and zones", "Point threshold", ["pointing distance where pointing begins"]),
        E("ring", "Size and zones", "Top band", ["zone top"]),
        E("ring", "Size and zones", "Bottom band", ["zone bottom"]),
        E("ring", "Ring keyboard", "Navigate the open ring with the keyboard", ["arrow keys"]),
        E("ring", "", "Restore Defaults", ["reset ring trigger gestures"]),
    ]

    static let overlay: [E] = [
        E("overlay", "Tessera windows", "Light or dark", anchor: "Appearance", ["light dark mode match system look theme windows"]),
        E("overlay", "", "Show on Screen", ["preview ring test try"]),
        E("overlay", "Theme", "Theme", ["colour scheme preset look save custom appearance"]),
        E("overlay", "Theme", "Save the current look as", anchor: "Save theme", ["create replace custom preset name"]),
        E("overlay", "Grid and hints", "Show the hint again", ["reset pointing hint"]),
        E("overlay", "Ring", "Show the ring", ["ring visible circle hidden invisible"]),
        E("overlay", "Ring", "Action name and input hints", ["ring label caption"]),
        E("overlay", "Ring", "Layout icons", ["ring icon style"]),
        E("overlay", "Ring", "Dashed circle where pointing begins", ["boundary dashed line"]),
        E("overlay", "Ring", "Frosted background", ["blur glass vibrancy"]),
        E("overlay", "Grid and hints", "Grid lines while picking a column", ["grid lines"]),
        E("overlay", "Grid and hints", "Number the grid's columns", ["column numbers"]),
        E("overlay", "Grid and hints", "Show \u{201C}click to add columns\u{201D} the first few times", anchor: "Pointing hint",
          ["hint click add columns"]),
        E("overlay", "Ring colours", "Ring", ["ring colour fill"]),
        E("overlay", "Ring colours", "Ring tint", ["ring colour strength"]),
        E("overlay", "Ring colours", "Lines and icons", ["stroke colour"]),
        E("overlay", "Ring colours", "Selected layout", ["accent highlight colour"]),
        E("overlay", "Ring colours", "Grid", ["grid colour"]),
        E("overlay", "Preview and label colours", "Snap preview", ["preview colour"]),
        E("overlay", "Preview and label colours", "Label", ["label colour"]),
        E("overlay", "Preview and label colours", "Label text", ["label text colour"]),
        E("overlay", "Preview and label colours", "Outline of the current frame", ["outline colour"]),
        E("overlay", "Preview and label colours", "Dimming", ["dim colour"]),
        E("overlay", "", "Restore Defaults", ["reset appearance overlay look"]),
    ]

    static let motion: [E] = [
        E("motion", "Ring selection", "Animate Ring selection", ["ripple orbit hover lift feedback motion reduce"]),
        E("motion", "Snap speed", "Speed", ["snap animation how fast windows move instant"]),
        E("motion", "Snap speed", "Duration", ["snap animation time seconds"]),
        E("motion", "Preview morph", "Animate the preview between selections", ["morph preview animation"]),
        E("motion", "Preview morph", "Spring response", ["preview animation bounce"]),
        E("motion", "", "Restore Defaults", ["reset motion"]),
    ]

    static let feedback: [E] = [
        E("feedback", "Messages", "Show messages", ["hud confirmation after snapping"]),
        E("feedback", "Messages", "Position", ["message hud where"]),
        E("feedback", "Messages", "Stays for", ["message hud how long seconds time"]),
        E("feedback", "Tips", "Show tips on their own", ["tips coach onboarding"]),
        E("feedback", "Tips", "Dim the screen behind tips", ["tips darken"]),
        E("feedback", "Tips", "Show Tips Again", ["tips reset seen"]),
        E("feedback", "Spoken feedback", "Announce the selection with VoiceOver", ["accessibility speak"]),
        E("feedback", "Messages", "Preview Shortcut", ["preview confirmation test message"]),
        E("feedback", "", "Restore Defaults", ["reset feedback messages tips announcements"]),
    ]

    static let automation: [E] = [
        E("automation", "URL automation", "Allow URL automation", ["url scheme links websites permission tessera"]),
        E("automation", "Command-line tool", "Install Command-Line Tool", ["cli terminal shell scripts reinstall path"]),
        E("automation", "Settings files", "Export settings…", ["export settings save backup json preferences"]),
        E("automation", "Settings files", "Import settings…", ["import settings restore backup json preferences"]),
    ]

    static let preview: [E] = [
        E("preview", "Preview", "Fill the preview with", ["preview style fill"]),
        E("preview", "Preview", "Fill opacity", ["preview transparency"]),
        E("preview", "Preview", "Border width", ["preview outline stroke thickness"]),
        E("preview", "Preview", "Match the window's corner radius", ["rounded corners"]),
        E("preview", "Preview", "Corner radius", ["rounded corners round"]),
        E("preview", "Label", "Show a label on the preview", ["preview label"]),
        E("preview", "Label", "Size in points", ["label dimensions"]),
        E("preview", "Label", "Slot name", ["label"]),
        E("preview", "Label", "Position", ["label where centre bottom"]),
        E("preview", "Around the preview", "Dim the windows the preview covers", ["dim neighbours darken"]),
        E("preview", "Around the preview", "Dim strength", ["dim amount darkness"]),
        E("preview", "Around the preview", "Outline where the window is now (dashed)", ["current frame outline dashed"]),
        E("preview", "", "Restore Defaults", ["reset window preview"]),
    ]

    static let updates: [E] = [
        E("updates", "Updates", "Last checked", ["update when last time"]),
        E("updates", "Updates", "Check Now", ["update now latest version new"]),
        E("updates", "Automatic updates", "Check for updates automatically", ["auto update"]),
        E("updates", "Automatic updates", "Frequency", ["update how often daily weekly"]),
        E("updates", "Automatic updates", "Download and install automatically", ["auto update install"]),
        E("updates", "Automatic updates", "Include beta versions", ["beta prerelease early"]),
        E("updates", "", "Restore Defaults", ["reset updates"]),
    ]

    static let about: [E] = [
        E("about", "About", "About Tessera", anchor: nil, ["version copy licence website links credits"]),
    ]
}
