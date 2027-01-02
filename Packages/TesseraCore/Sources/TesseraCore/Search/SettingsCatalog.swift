/// Every setting the Settings search can find, in sidebar order. The anchor (the title unless given) is the
/// literal the app tags that row with; `SettingsCatalogTests` checks each one is tagged in Tessera/UI.
public enum SettingsCatalog {
    public typealias E = SettingsEntry

    public static let entries: [SettingsEntry] = general + ring + shortcuts + cycles + displays + dragToSnap + splits
        + excludedApps + overlay + preview + motion + updates + automation + about

    static let general: [E] = [
        E("general", "Permissions", "Accessibility", ["grant accessibility permission move windows"]),
        E("general", "Startup", "Launch at login", ["start automatically open when mac starts"]),
        E("general", "Settings window", "Keep Settings on top", ["floating float pin unpin above other windows"]),
        E("general", "Settings window", "Understand searches with Apple Intelligence", anchor: "Apple Intelligence search",
          ["settings search on device model smart ai"]),
        E("general", "Menu bar", "Show the menu bar icon", ["status item top bar"]),
        E("general", "Menu bar", "Icon", ["menu bar symbol glyph picture"]),
        E("general", "Menu bar", "Show each item’s shortcut", anchor: "Show each item's shortcut", ["menu hotkey key equivalents"]),
        E("general", "Menu bar", "Status line", ["menu hint display windows tiled"]),
        E("general", "Menu bar", "What Just Happened?", ["menu explain last action"]),
        E("general", "Menu bar", "Tile All Windows", ["menu item arrange everything"]),
        E("general", "Menu bar", "Layouts submenu", ["menu item named layout workspace apply"]),
        E("general", "Menu bar", "Restore My Desk", ["menu item put windows back"]),
        E("general", "Menu bar", "Snap Front Window submenu", ["menu focus focused active frontmost"]),
        E("general", "Menu bar", "Columns submenu", ["menu"]),
        E("general", "Menu bar", "Don’t Tile the front app", ["menu item never auto tile exclude"]),
        E("general", "Menu bar", "Pause Automatic Tiling", ["menu item stop resume"]),
        E("general", "Menu bar", "Shortcuts…", ["menu item"]),
        E("general", "Menu bar", "Undo Last Move", ["menu revert"]),
        E("general", "Menu bar", "Redo Last Move", ["menu item again repeat undone"]),
        E("general", "Menu bar", "Show Check for Updates in the menu", anchor: "Check for Updates…", ["menu item"]),
        E("general", "Privacy", "Send crash and performance reports",
          ["diagnostics telemetry analytics sentry crash hang bug share data", "send feedback contact developer problem"]),
        E("general", "", "Restore Defaults", ["reset general"]),
    ]

    static let excludedApps: [E] = [
        E("excludedApps", "Never auto-tile", "Never auto-tile", anchor: "Never auto-tile",
          ["dictation utility floating pop-up never auto tile untiled skip automatic tiling keep floating manual ring snap", "dont tile this app"]),
        E("excludedApps", "Ignore completely", "Excluded apps", anchor: "Apps",
          ["exclude ignore app turn off for app disable in app conflict own shortcuts add running app choose"]),
        E("excludedApps", "", "Restore Defaults", ["reset excluded apps"]),
    ]

    static let shortcuts: [E] = [
        E("shortcuts", "Shortcuts", "Enable global shortcuts", ["use global hotkeys keyboard shortcuts on pause"]),
        E("shortcuts", "Shortcuts", "Add Shortcut", ["add hotkey hotkeys list new keyboard shortcut record bind keys"]),
        E("shortcuts", "", "Restore Defaults", ["reset shortcuts hotkeys"]),
    ]

    static let cycles: [E] = [
        E("cycles", "Cycles", "Cycles", anchor: nil, ["sequence repeat press step through layouts rotate"]),
        E("cycles", "", "Restore Defaults", ["reset cycles"]),
    ]

    static let splits: [E] = [
        E("splits", "Automatic tiling", "Learn from my adjustments", ["remember resize learned layout"]),
        E("splits", "Automatic tiling", "Resize neighbours to fill the display", ["reflow resize other windows apps adjacent"]),
        E("splits", "Automatic tiling", "Rebalance neighbours after snapping",
          ["ring hotkey shortcut snap corner rebalance balance empty space align neighbours"]),
        E("splits", "Automatic tiling", "Rebalance on",
          ["snap rebalance scope tiled displays only every display untiled loose windows"]),
        E("splits", "Automatic tiling", "Learn splits from Ring and shortcut snaps",
          ["save remember split after snap ring hotkey shortcut undo rollback"]),
        E("splits", "Automatic tiling", "Include covered windows when tiling",
          ["tile all windows tile evenly behind other windows overlapping fully obscured visible exposed"]),
        E("splits", "Swapping windows", "Drag a tiled window onto another to swap them",
          ["swap trade exchange switch places two windows drag and drop reorder rearrange"]),
        E("splits", "Closing and opening windows", "Fill the space when a window closes", ["app closes quit empty gap fill"]),
        E("splits", "Closing and opening windows", "When a window is minimised", ["minimise minimize dock restore retile gap empty space"]),
        E("splits", "Closing and opening windows", "When a window closes but its app keeps running",
          ["close button red dock still running background app retile gap empty space slack mail"]),
        E("splits", "Closing and opening windows", "When a corner window closes",
          ["corner stacked window expand partner restore saved split empty corner"]),
        E("splits", "Closing and opening windows", "Make room when a window opens", ["new window opens tile automatically fit in"]),
        E("splits", "Closing and opening windows", "Make room on", ["new window which displays tiled remembered split every any display two apps equal shares empty start"]),
        E("splits", "Closing and opening windows", "Wait before tiling a new app",
          ["delay seconds timer brief quick open finder utility new window tile later"]),
        E("splits", "Closing and opening windows", "When a new window won’t fit in a row",
          ["overflow keep group intact arrange in a grid minimum width system settings bounce rollback"]),
        E("splits", "Layout recovery", "Snap back immediately when a layout won’t fit",
          ["instant rollback quieter snap back faster animation glide refuse undo"]),
        E("splits", "Restoring a split", "Restore last order", ["window order arrangement"]),
        E("splits", "Restoring a split", "Empty space when order changes", ["gap placement follows neighbour"]),
        E("splits", "Learned splits", "Manage learned splits", anchor: "Learned splits", ["view saved window layouts display"]),
        E("splits", "Learned splits", "Forget All…", ["clear delete learned splits manage display monitor remembered layouts"]),
        E("splits", "Named layouts", "Named layouts",
          ["workspace arrangement snapshot writing coding meeting apply rename delete update layout"]),
        E("splits", "Named layouts", "Save Current Arrangement…", ["new named layout snapshot save windows positions"]),
        E("splits", "Restore My Desk", "Restore My Desk", anchor: "Restore desk",
          ["put windows back unplugged monitor dock undock restart external display messy"]),
        E("splits", "Restore My Desk", "Remember where windows settle",
          ["stop remembering desk arrangement record positions privacy"]),
        E("splits", "Restore My Desk", "Forget Remembered Desks…", ["clear delete remembered desk positions privacy"]),
        E("splits", "", "Restore Defaults", ["reset splits"]),
    ]

    static let displays: [E] = [
        E("displays", "This display", "Use Automatic", anchor: "Display profile", ["reset monitor override automatic columns spacing group tiling"]),
        E("displays", "This display", "Columns", ["column count rows how many columns grid portrait"]),
        E("displays", "This display", "Gap",
          ["space between windows tiled apps no gap touching spacing gutter remove gap"]),
        E("displays", "This display", "Padding", ["margin screen edge around border inset"]),
        E("displays", "Last window", "When one window remains", ["single solo last window alone monitor fullscreen maximise fill centre third half keep position custom ultrawide"]),
        E("displays", "Last window", "Learn manual moves and resizes", ["remember last window size app placement position per display"]),
        E("displays", "Last window", "Apply when opening alone", ["restore lone app reopening by itself"]),
        E("displays", "Group tiling", "Group tiling layout", ["tile all windows evenly automatic side by side top to bottom prefer a grid stack"]),
        E("displays", "Group tiling · Advanced", "Minimum tile width", ["smallest window width group tiling"]),
        E("displays", "Group tiling · Advanced", "Minimum tile height", ["smallest window height group tiling"]),
        E("displays", "Group tiling · Advanced", "Maximum tiling columns", ["group grid max columns limit"]),
        E("displays", "Group tiling · Advanced", "Maximum tiling rows", ["group grid max rows limit"]),
        E("displays", "Group tiling · Advanced", "Full-height tile side", ["half window left right primary tall group grid"]),
        E("displays", "Automatic spacing", "Default gap", anchor: "New displays gap",
          ["default space between windows other monitors"]),
        E("displays", "Automatic spacing", "Default padding", anchor: "New displays padding",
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
        E("ring", "Gestures", "Directions: flick towards a layout", ["flick gesture direction mouse"]),
        E("ring", "Gestures", "Pointing: slow down to pick a column", ["point gesture column mouse"]),
        E("ring", "Gestures", "Click while pointing to span several columns", ["span multiple columns click mouse"]),
        E("ring", "Gestures", "Scroll while holding to change the column count", ["scroll wheel mouse trackpad columns"]),
        E("ring", "Gestures", "Press and release without moving to tile all windows", ["tap tile all tile evenly"]),
        E("ring", "Directions", "What each direction does", anchor: "Directions", ["wedge layout per direction assign", "left right half halves quarters corner"]),
        E("ring", "Size and gesture zones", "Radius", ["ring size bigger smaller"]),
        E("ring", "Size and gesture zones", "Thickness", ["ring width thick thin"]),
        E("ring", "Size and gesture zones", "Point threshold", ["pointing distance where pointing begins"]),
        E("ring", "Size and gesture zones", "Top band", ["zone top"]),
        E("ring", "Size and gesture zones", "Bottom band", ["zone bottom"]),
        E("ring", "Ring keyboard", "Navigate the open Ring with the keyboard", anchor: "Navigate the open ring with the keyboard", ["arrow keys"]),
        E("ring", "", "Restore Defaults", ["reset ring trigger gestures"]),
    ]

    /// In the Ring pane. After Displays, because equal matches keep this order and "edge" also stands for padding there.
    static let dragToSnap: [E] = [
        E("ring", "Drag to snap", "Snap windows dragged to a screen edge",
          ["drag to snap mouse edge corner macos tiling"]),
        E("ring", "Drag to snap", "Left and right edges", ["drag to snap side edge mouse"]),
        E("ring", "Drag to snap", "Corners", ["drag to snap corner mouse"]),
        E("ring", "Drag to snap", "Top edge", ["drag to snap maximise maximize mouse"]),
        E("ring", "Drag to snap", "Pause at shared edges",
          ["drag to snap delay wait seconds between two displays monitors cross next screen dwell"]),
    ]

    static let overlay: [E] = [
        E("overlay", "Tessera windows", "Light or dark", anchor: "Appearance", ["light dark mode match system look theme windows"]),
        E("overlay", "Ring", "Show on Screen", ["preview ring test try"]),
        E("overlay", "Theme", "Theme", ["colour scheme preset look save custom appearance"]),
        E("overlay", "Theme", "Save as Theme…", anchor: "Save theme", ["create replace custom preset name save the current look"]),
        E("overlay", "Grid and hints", "Show the Hint Again", anchor: "Show the hint again", ["reset pointing hint"]),
        E("overlay", "Ring", "Show the Ring", anchor: "Show the ring", ["ring visible circle hidden invisible", "i dont want the ring", "hide the ring", "turn off the ring"]),
        E("overlay", "Ring", "Action name and input hints", ["ring label caption"]),
        E("overlay", "Ring", "Layout icons", ["ring icon style"]),
        E("overlay", "Ring", "Dashed circle where pointing begins", ["boundary dashed line"]),
        E("overlay", "Ring", "Frosted background", ["blur glass vibrancy"]),
        E("overlay", "Grid and hints", "Grid lines while picking a column", ["grid lines"]),
        E("overlay", "Grid and hints", "Number the grid’s columns", anchor: "Number the grid's columns", ["column numbers"]),
        E("overlay", "Grid and hints", "Show “click to add columns” the first few times", anchor: "Pointing hint",
          ["hint click add columns"]),
        E("overlay", "Theme › Customise colours", "Ring", ["ring colour fill"]),
        E("overlay", "Theme › Customise colours", "Ring tint", ["ring colour strength"]),
        E("overlay", "Theme › Customise colours", "Lines and icons", ["stroke colour"]),
        E("overlay", "Theme › Customise colours", "Selected layout", ["accent highlight colour"]),
        E("overlay", "Theme › Customise colours", "Grid", ["grid colour"]),
        E("overlay", "Theme › Customise colours", "Snap preview", ["preview colour"]),
        E("overlay", "Theme › Customise colours", "Label", ["label colour"]),
        E("overlay", "Theme › Customise colours", "Label text", ["label text colour"]),
        E("overlay", "Theme › Customise colours", "Outline of the current frame", ["outline colour"]),
        E("overlay", "Theme › Customise colours", "Dimming", ["dim colour"]),
        E("overlay", "", "Restore Defaults", ["reset appearance overlay look"]),
    ]

    static let motion: [E] = [
        E("motion", "Ring selection", "Animate Ring selection", ["ripple orbit hover lift feedback motion reduce"]),
        E("motion", "Snap speed", "Speed", ["snap animation speed how fast windows move instant"]),
        E("motion", "Snap speed", "Duration", ["snap animation time seconds custom duration"]),
        E("motion", "Preview transition", "Animate the preview between selections", ["morph preview animation transition"]),
        E("motion", "Preview transition", "Transition duration", anchor: "Transition speed", ["transition speed", "spring response preview animation bounce glide"]),
        E("motion", "Messages", "Show messages", ["hud confirmation after snapping feedback"]),
        E("motion", "Messages", "Position", ["message hud where"]),
        E("motion", "Messages", "Stays for", ["message hud how long seconds time"]),
        E("motion", "Messages", "Preview Shortcut", ["preview confirmation test message"]),
        E("motion", "Tips", "Show tips on their own", ["tips coach onboarding"]),
        E("motion", "Tips", "Dim the screen behind tips", ["tips darken"]),
        E("motion", "Tips", "Show Tips Again", ["tips reset seen"]),
        E("motion", "Spoken feedback", "Announce the selection with VoiceOver", ["accessibility speak voiceover sound audio speech"]),
        E("motion", "", "Restore Defaults", ["reset motion feedback messages tips announcements"]),
    ]

    static let automation: [E] = [
        E("automation", "URL automation", "Allow URL automation", ["advanced url scheme links websites permission tessera"]),
        E("automation", "Command-line tool", "Install Command-Line Tool", ["advanced cli terminal shell scripts reinstall path"]),
        E("automation", "Settings files", "Export Settings…", anchor: "Export settings…", ["advanced export settings save backup json preferences"]),
        E("automation", "Settings files", "Import Settings…", anchor: "Import settings…", ["advanced import settings restore backup json preferences"]),
    ]

    static let preview: [E] = [
        E("preview", "Preview", "Screen Recording", ["permission window snapshot capture"]),
        E("preview", "Preview", "Fill the preview with", ["preview style fill"]),
        E("preview", "Preview", "Fill opacity", ["preview transparency"]),
        E("preview", "Preview", "Border width", ["preview outline stroke thickness"]),
        E("preview", "Preview", "Match the window’s corner radius", anchor: "Match the window's corner radius", ["rounded corners"]),
        E("preview", "Preview", "Corner radius", ["rounded corners round"]),
        E("preview", "Label", "Show a label on the preview", ["preview label"]),
        E("preview", "Label", "Size in points", ["label dimensions"]),
        E("preview", "Label", "Slot name", ["label"]),
        E("preview", "Label", "Position", ["label where centre bottom"]),
        E("preview", "Around the preview", "Dim the windows the preview covers", ["dim neighbours darken"]),
        E("preview", "Around the preview", "Dim strength", ["dim amount darkness"]),
        E("preview", "Around the preview", "Outline where the window is now (dashed)", ["current frame outline dashed"]),
        E("preview", "Around the preview", "Outline where neighbours will move", ["neighbour preview make room new position other windows"]),
        E("preview", "", "Restore Defaults", ["reset window preview"]),
    ]

    static let updates: [E] = [
        E("updates", "Updates", "Last checked", ["update when last time"]),
        E("updates", "Updates", "Check for Updates", anchor: "Check Now", ["check now", "update now latest version new"]),
        E("updates", "Automatic updates", "Check for updates automatically", ["auto update"]),
        E("updates", "Automatic updates", "Frequency", ["update how often daily weekly"]),
        E("updates", "Automatic updates", "Download and install automatically", ["auto update install"]),
        E("updates", "Automatic updates", "Include beta versions", ["beta prerelease early update channel"]),
        E("updates", "", "Restore Defaults", ["reset updates"]),
    ]

    static let about: [E] = [
        E("about", "About", "About Tessera", anchor: nil, ["version copy licence website links credits"]),
    ]
}
