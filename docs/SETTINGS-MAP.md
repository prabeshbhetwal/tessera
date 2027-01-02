# Tessera settings map

This is the source inventory for the current checkout. The portable settings live in `~/Library/Application Support/Tessera/settings.json`. Pane organisation changes the route to a setting. The versioned file and automation command identifiers retain their existing meanings.

| Sidebar group | Panes |
| --- | --- |
| *(top)* | General |
| Controls | Ring, Shortcuts, Cycles |
| Windows | Displays, Splits, Excluded Apps |
| Presentation | Appearance, Window Preview, Motion & Feedback |
| System | Updates, Advanced |

About sits on the clickable Tessera brand footer at the bottom of the sidebar (**⌘0**). Existing ⌘1–9 shortcuts keep their assignments (⌘9 opens Motion & Feedback). Window Preview, Updates and Advanced use the sidebar or search. Appearance keeps the internal pane key `overlay` and Advanced keeps `automation`.

## Live preview

Ring, Cycles, Displays, Splits, Appearance, Window Preview and Motion & Feedback have visual examples. On these panes the preview sits beside the form, or opens underneath it on narrow windows. **⌥⌘P** toggles the panel or drawer. Expand Preview shows the same example at a larger size. Choose Interactive Demo where available to try the controls. Point to a visual setting, edit it or open it from search to see its effect. Illustrations show the geometry or timing the control changes. A labelled comparison explains settings that apply only under certain conditions. Informational actions within a visual pane leave the sample in place.

General, Shortcuts, Excluded Apps, Updates, Advanced and About use the full form width. Their controls, info buttons and confirmations explain their behaviour. A layout shortcut’s editor offers **Preview layout** for its assigned command.

Motion & Feedback automatically demonstrates Ring selection, moving a snapped window, or moving the translucent destination between layouts, and **Stays for** shows a sample receipt for the configured time. Reduce Motion keeps the automatic examples still.

## General

| Pane and section | Controls and persistence |
| --- | --- |
| General · Startup | **Launch at login** uses macOS Login Items. `launchAtLogin` mirrors registration and approval status. |
| General · Settings window | **Keep Settings on top** puts the Settings window at the macOS floating level. It drops to the normal level while System Settings or a permission prompt is in front or being opened from Tessera. Turning it off uses the normal window level. **Restore Defaults** turns it back on. `keepsSettingsOnTop` reads and writes the optional JSON field `settingsWindowOnTop`, which defaults on for older files. |
| General · Settings window | **Understand searches with Apple Intelligence** sets `searchUsesAppleIntelligence` (off by default; a stored choice is kept). Shown on macOS 26 or later where on-device Apple Intelligence search is supported; local search remains available everywhere. |
| General · Menu bar | **Show the menu bar icon** sets `showMenuBarIcon`. **Icon** selects `menuBarIcon` (Tiles, Badge, Slot, Mosaic, Ring, Split, Columns, Quarters). **Show each item’s shortcut** sets `menuBarItems.shortcutKeys`. **Customise menu items** (collapsed by default) holds `menuBarItems.statusLine`, `.undo`, `.redo`, `.explain`, `.tileAll`, `.restoreDesk`, `.layoutsSubmenu`, `.snapSubmenu`, `.columnsSubmenu`, `.dontTile`, `.pauseTiling`, `.shortcuts` and `.checkForUpdates`. The last two start off on a new install only: a saved value is kept, and a file without them (or an earlier install with no file) has them on. **Restore Defaults** turns them off. Settings and Quit are always in the visible app menu, and a waiting update can bring back its menu entry. **Layouts** also stays hidden until a named layout exists. |
| General · Privacy | **Send crash and performance reports** is off by default. It writes `sendsDiagnosticReports` to this Mac’s preferences, so it stays outside `settings.json`, export and import. Nothing starts or is stored while it is off. Turning it off also deletes waiting reports. **Send Feedback…** shows while it is on. |

## Setup and menu actions

A new install starts with `splitTilesNewWindow` and `splitFillsClosedGap` off. **Restore Defaults** in Splits turns both on. The menu’s **Don’t Tile** edits `autoTileExcludedBundleIDs`. **Pause Automatic Tiling** ends when Tessera quits. While it is on, Splits shows a note with **Resume** under **Closing and opening windows**. Setup records its progress (`onboardingStep`, `setupUnfinishedStep`, `startedAsNewInstall`) in the app’s preferences, so a failed settings save can’t lose it.

## Controls

| Pane and section | Controls and persistence |
| --- | --- |
| Ring · Trigger | **Chord** records the side-specific modifier key codes in `trigger.keyCodes`. The default is left Control, left Option and left Command. |
| Ring · Gestures | `ring.directions` selects by flick. `ring.pointing` selects a slot by pointing. `ring.clickToSpan` extends a pointed span. `ring.scrollChangesColumns` adjusts density while holding the trigger. `ring.tapTilesWindows` runs Tile All Windows on an unmoved press and release, using the same saved splits and per-display group layouts as the menu command. |
| Ring · Drag to snap | **Snap windows dragged to a screen edge** sets `dragSnap.enabled` (off by default). **Left and right edges**, **Corners** and **Top edge** set `dragSnap.sides`, `.corners` and `.top`, which give halves, quarters and the whole display and all start on. **Pause at shared edges** sets `dragSnap.sharedEdgePause` (0.2–2 s, 0.5 by default). Older files load with these defaults. An orange note names the edges that macOS’s own window tiling keeps. Tessera reads that setting and never writes it. |
| Ring · Directions | Each of the eight directions edits one member of `ring.wedges`. The order starts at Up and goes clockwise. |
| Ring · Size and gesture zones | Collapsed by default (auto-expands on search). **Radius**, **Thickness**, **Point threshold**, **Top band** and **Bottom band** edit `ring.radius`, `.thickness`, `.flickDistance`, `.topBand` and `.bottomBand`. Radius and thickness derive the centre cancellation area. Valid geometry keeps all eight icon centres reachable by flicking. Bands apply to landscape pointing. |
| Ring · Ring keyboard | **Navigate the open ring with the keyboard** sets `ringKeyNavigation`. The key reference covers arrows, span extension, band changes, digits, column count, display cycling, applying and cancelling. |
| Shortcuts | **Enable global shortcuts** (`hotkeysEnabled`) gates global bindings. Add, edit, record, enable, clear and remove individual `hotkeys` entries. Groups are Windows, Columns, Displays, Cycles and Other. Each entry has its own stable `id`, `hotkey.keyCode`, `hotkey.modifiers`, `enabled` and `command`. The modifiers represent Control, Option, Command, Shift and Fn. Conflicts, paused state and missing cycle references are derived. |
| Shortcuts · Redo for earlier installs | Settings saved before Redo existed (`menuBarItems` without `redo`) get the stock ⌃⌥⇧Z binding when they load, if no saved binding, on or off, uses those keys. Nothing is written until the next save, which adds `menuBarItems.redo`, so a deleted Redo shortcut stays deleted. |
| Shortcuts · Command editor | Commands may target an action, a column span and band, a named cycle, display selection or movement, tiling, split actions, column count, Undo, Redo or opening Settings or help. Legacy file import and export commands from older settings show a plain read-only notice and cannot execute from shortcuts. |
| Cycles | Add or remove named cycles, edit the `name`, choose a `display` (current, under the pointer, numbered or by ID), and add, edit, reorder or remove the ordered `steps`. Each step is a window action or a column span with band. Positive slot numbers count from the start (left or top), negative numbers from the other edge. The default left and right cycles target the current display. Renames update referring shortcuts. |

## Windows

| Pane and section | Controls and persistence |
| --- | --- |
| Displays · Connected displays | Each display has its own **Columns** (or **Rows** in portrait), **Gap** and **Padding**. The per-display profile in `displayOverrides[DisplayID.storageKey]` stores `columns`, `gap`, `padding`, the grid override flag `isUserOverride` and optional `groupLayout`. **Use Automatic** removes the entire override. Disconnected profiles stay in the settings file. When identical connected screens lack distinct persistent identifiers, Tessera uses automatic sizing and offers current-screen, pointer and numbered targeting. |
| Displays · Group tiling | **Group tiling layout** sets `groupLayout.preference`. **Automatic** tries a line then a grid. **Side by side** (or **Top to bottom** in portrait) uses one line in the display’s orientation. **Prefer a grid** tries a grid before a line for groups of three or more. Two windows use halves in the usual direction when they fit. Group capacity uses space after gap and padding. The Ring’s pointing grid has separate sizing. |
| Displays · Advanced group tiling | `groupLayout.minimumTileWidth` defaults to 640 pt (200–2400 pt) and `minimumTileHeight` to 400 pt (160–1600 pt). `maximumColumns` defaults to 8 (1–16) and `maximumRows` to 3 (1–4). **Full-height tile side** sets `fullHeightSide` for a three-window landscape grid with one full-height tile. **Restore Group Defaults** resets this display’s group options while keeping its other settings. |
| Displays · When one window remains | `soloLayouts[DisplayID.storageKey]` stores the display default (`mode`: Fill display, Keep size and position, Centred third, Centred half, Centred two-thirds, or Custom size and position with `custom`), plus **Last-window preferences** (`learn`: **Learn manual moves and resizes**; `restoreOnOpen`: **Apply when opening alone**; per-app saved frames in `apps` and keep-in-place overrides in `keepApps`). Custom display frames and per-app choices can also be set from the menu bar under **Snap Front Window › Last Window**. |
| Displays · Automatic spacing | **Gap** and **Padding** set `defaultGap` and `defaultPadding` for every display that is still automatic. |
| Displays · Automatic column sizing | Collapsed by default (auto-expands on search). **Minimum**, **Ideal** and **Maximum column width**, **Minimum portrait row height** and **Column limit** set `sizing.minColumnWidth`, `.idealColumnWidth`, `.maxColumnWidth`, `.minRowHeight` and `.maxColumns`. Portrait orientation reuses the column-width rule for rows. Minimum portrait row height tightens the row limit when it exceeds minimum column width. |
| Splits · Automatic tiling | **Learn from my adjustments** (`learnSplits`), **Resize neighbours to fill the display** (`splitReflowsNeighbours`), **Rebalance neighbours after snapping** (`splitRebalancesOnSnap`), and **Include covered windows when tiling** (`tileIncludesCoveredWindows`). Collapsed **Snap rebalancing options** holds **Rebalance on** (`splitSnapRebalanceScope`) and **Learn splits from Ring and shortcut snaps** (`splitLearnsFromSnaps`). |
| Splits · Swapping windows | **Drag a tiled window onto another to swap them** sets `dragSwapsWindows`, on by default and for older files. It doesn't depend on **Learn from my adjustments**. |
| Splits · Closing and opening windows | **Fill the space when a window closes** (`splitFillsClosedGap`) and **Make room when a window opens** (`splitTilesNewWindow`). Collapsed **Closing and minimise rules** holds **When a window is minimised** (`splitOnMinimise`), **When a window closes but its app keeps running** (`splitOnCloseKeepsRunning`), and **When a corner window closes** (`splitCornerCloseAction`). Collapsed **New window and overflow rules** holds **Make room on** (`splitNewWindowScope`), **Wait before tiling a new app** (`splitNewWindowWait`), **When a new window won’t fit in a row** (`splitJoinOverflowAction`). |
| Splits · Layout recovery | **Snap back immediately when a layout won’t fit** (`splitInstantRollback`) covers manual tiling, rebalancing and new windows. |
| Splits · Restoring a split | **Restore last order** controls `splitRestoresOrder`. **Empty space when order changes** (`splitGapPlacement`, disabled while **Restore last order** is on) keeps an existing gap between the same two positions in the row or moves it with its neighbour. Saved grids keep their exact slots. |
| Splits · Learned splits | Manage by connected or disconnected display. Filter by app, select or forget individual layouts, or confirm forgetting on a display or across all displays (**Forget All…** appears when learned splits exist). `learnedSplits` stores `key.display`, `key.apps`, `slots` (each `bundleID` with normalised `rect.x`, `.y`, `.width` and `.height`), `updated`, optional `gap`, `usableWidth` and `usableHeight` (the gap it was made with, and the size of the area it was made in) and `pinned` (saved with **Remember Split**, so never dropped to make room), and optional `resizePreferences` observations (`slot`, `count`, `updated`). |
| Splits · Named layouts | Save, apply, rename, update and delete layouts, and set their shortcuts. `namedLayouts` stores each layout’s `name` and `places`: the app’s `bundleID`, the `display` key and a `rect` as shares of the display’s usable area after padding and gap. No window titles. Up to 50 layouts of 100 windows. A shortcut refers to its layout by name, so renaming a layout updates it and deleting a layout removes it. |
| Splits · Restore My Desk | **Restore My Desk** runs the command; the caption gives the number of remembered arrangements and when the newest is from. **Remember where windows settle** sets `remembersDesk` (on by default). **Forget Remembered Desks…** deletes `desks.json` after asking, and says so if it couldn’t. It stays available while the file exists, even one that can’t be read. |
| Excluded Apps | **Never auto-tile** (`autoTileExcludedBundleIDs`) keeps floating utility or dictation apps out of automatic tiling while still allowing manual snaps. **Ignore completely** (`excludedBundleIDs`) turns off Tessera completely for listed apps. |

## Presentation

| Pane and section | Controls and persistence |
| --- | --- |
| Appearance · Tessera windows | `appearance` changes Tessera's own windows. Match System follows macOS. Light and Dark are overrides. |
| Appearance · Theme | `themeName` selects Default, Minimal, Glass or a member of `customThemes`. **Save as Theme…** opens a modal sheet to save the current look under a name; delete appears for custom themes. Editing built-in colours makes a custom copy. **Customise colours** (collapsed by default) holds all ten colour controls: **Ring**, **Ring tint**, **Lines and icons**, **Selected layout**, **Grid**, **Snap preview**, **Label**, **Label text**, **Outline of the current frame** and **Dimming** (`Theme.ring.fillHex`, `.ring.opacity`, `.ring.strokeHex`, `.accentHex`, `.ring.gridHex`, `.previewHex`, `.labelHex`, `.labelTextHex`, `.outlineHex` and `.dimHex`). |
| Appearance · Ring | `ring.showRing`, `.showActionLabels`, `.iconStyle` (layout pictures or arrows), `.showBoundary` and `.frosted` control visibility, caption, icon style, pointing boundary and blur. **Show on Screen** previews the Ring without moving a window. `.showBoundary` wraps the stored optional `.boundary`. Hiding the Ring leaves its gestures available. |
| Appearance · Grid and hints | `ring.showGrid`, `.showColumnNumbers` and `.showPointingHint` control grid lines, numbering and the initial click-to-span hint. The latter two wrap `.columnNumbers` and `.pointingHint`. **Show the hint again** appears once the hint has been seen and clears `ring.pointingHintsSeen`. |
| Window Preview · Preview | `preview.style` wraps the optional `preview.previewStyle`. Choose a tinted box, a window snapshot or the moving app’s icon. Snapshot mode uses macOS Screen Recording permission. Also edit `preview.opacity`, `.borderWidth`, `.useWindowCornerRadius` and `.cornerRadius`. The window-matching option uses a standard 10-point macOS approximation. |
| Window Preview · Label | `preview.showLabel`, `.labelShowsSize`, `.labelShowsSlot` and `.labelPosition` control label visibility, contents and placement. Turning both content options off hides the label. |
| Window Preview · Around the preview | `preview.showNeighbours` and `.dimStrength` control dimming of windows the preview covers. Dim strength also applies to tips and remains available when either effect is enabled. `.showCurrentOutline` wraps the optional `.outlineCurrent` for showing the moving window’s original frame. `.showNeighbourGoals` wraps the optional `.outlineNeighbourGoals` for showing where neighbours that make room will go. Both are on when their key is missing. |
| Motion & Feedback · Ring selection | **Animate Ring selection** controls the travelling selection marker and neighbouring layout lift. `ring.selectionMotionEnabled` wraps the optional `ring.selectionMotion`, which defaults on when absent from an older file. Turning it off or enabling macOS Reduce Motion keeps a stationary marker. |
| Motion & Feedback · Snap speed | **Speed** presets (Instant, Snappy, Smooth, Fluid, Relaxed) and collapsible **Custom duration** (**Duration**) edit `snapDuration` through `snapSeconds`. The custom range is 0–1 second. |
| Motion & Feedback · Preview transition | **Animate the preview between selections** (`preview.morph`) gates animation between selections and **Transition duration** (`.springResponse`, 0–0.4 seconds, shown when enabled) controls how long the transition takes. Zero is instant. Reduce Motion overrides window glides and preview animation. |
| Motion & Feedback · Messages | `showHUD`, `hudPosition`, `hudSeconds` and **Preview Shortcut** control on-screen confirmations and sample previews. |
| Motion & Feedback · Tips | `help.autoShow` and `.dimScreen` control automatic coach cards and backdrop dimming. **Show Tips Again** appears once tips have been seen and clears `help.seenMoments`. Coach history for **What Just Happened?** is in memory. |
| Motion & Feedback · Spoken feedback | **Announce the selection with VoiceOver** sets `announceSelection`. The Ring posts distinct preview labels while VoiceOver is enabled. |

## System and About

| Pane and section | Controls and persistence |
| --- | --- |
| Updates | Shows Last checked, Check for Updates, update availability and a reopen warning when the running build was replaced (the menu bar also offers **Check for Updates…** when enabled or when an update is waiting). `updates.checkAutomatically`, `.interval`, `.installAutomatically` and `.includeBetas` control checks, frequency, installation and channel (beta builds display a read-only **Update channel: Beta** row). Frequency offers Daily, Weekly, Fortnightly and Monthly. Defaults are weekly checks on, automatic install off and betas off. |
| Advanced · URL automation | **Allow URL automation** is an explicit local opt-in, off by default. The `urlAutomationEnabled` user default stays outside JSON import and export. URL commands support a restricted command set. |
| Advanced · Command-line tool | Install or reinstall the bundled helper as a link in `~/.local/bin`. **Copy** supplies the PATH instruction. `cliLinkTarget` tracks ownership of the link. The local socket has its own same-account trust boundary, independent of the helper link. |
| Advanced · Settings files | **Import Settings…** validates and replaces the settings document, keeping a backup of its previous state. **Export Settings…** writes a copy. The same data operations are available through the CLI. OS consent, file-link ownership and the URL opt-in stay local. A save error appears in the Settings banner, with **Retry** for recoverable writes. |
| About | Opened from the sidebar’s brand footer (**⌘0**). Shows version and build (with copy icon), copyright and project links. It has no settings fields. |

## Compatibility and local state

| Data | Meaning |
| --- | --- |
| `schemaVersion` | Storage format version, currently 2. Import and recovery recognise existing beta settings. This number is not a control. |
| Saved geometry | On launch, Tessera backs up the original file before repairing supported cases of invalid finite legacy geometry. Explicit imports validate the supplied geometry before replacing active settings. |
| `ring.deadZone` | Legacy file field, still read for validation and for the Point threshold slider's lower bound. Hit testing uses the live geometric cancellation radius. |
| `splitGapWhenGrowing` | Compatibility-only field (`fixed` or `shrinks`), retained for file round trips. |
| `displayOverrides[*].isUserOverride` | Saved compatibility flag. Presence of an entry in `displayOverrides` determines whether the display has an override. |
| `Theme.preview` and `preview` | Saved themes hold preview presets. The top-level `preview` is the active state. Theme selection copies preview styling while preserving the active morph and spring settings. |
| `SettingsCompactSidebar`, `SettingsSidebarWidth`, `TesseraSettings` window frame | Local navigation preferences written by sidebar toggling or resizing and macOS window autosave. Outside import and export. |
| `onboardingStep` and permission state | Local onboarding resume checkpoint. macOS controls Accessibility, Screen Recording, Login Items, VoiceOver, Reduce Motion and Reduce Transparency. Match System uses the OS appearance. Tessera does not grant permissions through settings-file import. |
| `desks.json` | Beside `settings.json`, readable only by this account (wider permissions are corrected on load), never imported or exported. For each set of connected displays (up to 8) it stores the last 5 arrangements that differ: when each settled and up to 200 windows, with app, display, position, and the process, its start time and the window number used to recognise a window until its app or the Mac restarts. No window titles. A damaged file is treated as empty. |
| Runtime state | Search text and selection (cleared when Settings closes), recorder state, window history, Undo and Redo, split membership by Space, temporary overlays, connected display geometry and the help journal are session-only. |

The native app and CLI target macOS 15 or later. Apple Intelligence search additionally requires a build with Foundation Models support and an available on-device model on macOS 26 or later. This routing describes the checkout. Beta.34 used the previous pane layout and Sparkle 2.10.0. This checkout pins Sparkle 2.10.1 and exercises a beta.34 export with a schema compatibility fixture.

## Search and resets

- Search routes use the [settings catalog](../Packages/TesseraCore/Sources/TesseraCore/Search/SettingsCatalog.swift) and the matching SwiftUI anchors. A pane route may cover a collection, such as Cycles or Excluded Apps. Temporary alert actions, individual cycle steps, user theme names and per-app records are edited from their section.
- Per-display search goes to the first connected display's matching control. Other displays remain accessible in Displays. Learned-split management requires a saved layout.
- Search switches are limited to simple Boolean controls with the same gating as their pane. Actions, permission grants, login registration and theme-backed controls open their home instead.
- The current context determines availability. The menu bar and message master switches gate their own subcontrols, pointing gates pointing-only features, split learning gates automatic layout options, and automatic update checks gate frequency and automatic installation.
- Restore Defaults is pane-scoped. The reset details below describe what is written.

| Pane | Reset scope |
| --- | --- |
| General | Login registration, Apple Intelligence search and menu bar settings. Turns off crash and performance reports. Restores the default floating Settings window. The login item is changed through macOS. |
| Ring | Chord, gestures, drag to snap, wedges, geometry and keyboard navigation. Ring appearance and Ring selection motion stay in their own panes. |
| Shortcuts | Restores stock bindings and keeps user-added ones. Re-enables global hotkeys. |
| Cycles | Restores the stock left and right cycles. Shortcuts that refer to a removed cycle stay visible and are disabled. |
| Displays | Clears all saved display overrides and last-window layouts (`soloLayouts` and pinned solo entries), and resets automatic gap, padding and sizing. |
| Splits | Resets learning, swapping, automatic-layout policy and **Remember where windows settle**. Keeps learned splits, named layouts and remembered desks, which have their own delete and forget actions. |
| Excluded Apps | Clears both excluded bundle ID lists. |
| Appearance | Returns Tessera windows to Match System, selects the default palette and restores Ring look controls and pointing-hint history. Keeps saved custom themes and the active Window Preview settings. |
| Window Preview | Resets preview styling, label and surroundings. Updates the selected custom theme's saved preview styling and keeps the palette and motion settings. |
| Motion & Feedback | Restores the default Ring selection animation, snap duration, selected theme’s preview transition values, messages, VoiceOver selection announcements and tip options. **Show Tips Again** resets tip history separately. |
| Updates | Resets update check, installation and channel preferences. |

Advanced and About have independent actions rather than a generic pane reset. The URL switch, CLI installation and OS permissions are managed separately from settings-file replacement.
