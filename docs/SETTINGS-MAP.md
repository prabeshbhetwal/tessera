# Tessera settings map

This is the source inventory for the current checkout. The portable settings live in `~/Library/Application Support/Tessera/settings.json`. Pane organisation changes the route to a setting. The versioned file and automation command identifiers retain their existing meanings.

| Sidebar group | Panes |
| --- | --- |
| App | General, Automation & Data |
| Controls | Ring, Shortcuts, Cycles |
| Windows | Displays, Splits, Excluded Apps |
| Presentation | Appearance, Window Preview, Motion, Feedback |
| Tessera | Updates, About |

Existing ⌘1–9 shortcuts keep their assignments and ⌘0 opens About. Automation & Data, Window Preview, Feedback and Updates use the sidebar or search. Appearance keeps the internal pane key `overlay`.

## Live preview

Ring, Cycles, Displays, Splits, Appearance, Window Preview, Motion and Feedback have visual examples. On these panes the preview sits beside the form, or opens underneath it on narrow windows. **⌥⌘P** expands or collapses the drawer. Point to a visual setting, edit it or open it from search to see its effect. Illustrations show the geometry or timing the control changes. A labelled comparison explains settings that apply only under certain conditions. Informational actions within a visual pane leave the sample in place.

General, Automation & Data, Shortcuts, Excluded Apps, Updates and About use the full form width. Their controls, info buttons and confirmations explain their behaviour. A layout shortcut’s editor offers **Preview layout** for its assigned command.

Motion automatically demonstrates Ring selection, moving a snapped window, or moving the translucent destination between layouts. Feedback’s **Stays for** shows a sample receipt for the configured time. Reduce Motion keeps the automatic examples still.

## App

| Pane and section | Controls and persistence |
| --- | --- |
| General · Startup | **Launch at login** uses macOS Login Items. `launchAtLogin` mirrors registration and approval status. |
| General · Settings window | **Keep Settings on top** puts the Settings window at the macOS floating level. Turning it off uses the normal window level. **Restore Defaults** turns it back on. `keepsSettingsOnTop` reads and writes the optional JSON field `settingsWindowOnTop`, which defaults on for older files. |
| General · Settings window | **Understand searches with Apple Intelligence** sets `searchUsesAppleIntelligence`. It defaults on where the on-device model is available and leaves local search available everywhere. |
| General · Menu bar | **Show the menu bar icon** sets `showMenuBarIcon`. **Icon** selects `menuBarIcon` (Tiles, Badge, Slot, Mosaic, Ring, Split, Columns, Quarters). **Show each item's shortcut** sets `menuBarItems.shortcutKeys`. These options are separate from global hotkey bindings. |
| General · Menu items | `menuBarItems.statusLine`, `.explain`, `.snapSubmenu`, `.columnsSubmenu`, `.shortcuts`, `.undo` and `.checkForUpdates` control the optional entries. Settings and Quit are always in the visible app menu. A waiting update can bring back its menu entry. |
| Automation & Data · URL automation | **Allow URL automation** is an explicit local opt-in, off by default. The `urlAutomationEnabled` user default stays outside JSON import and export. URL commands support a restricted command set. |
| Automation & Data · Command-line tool | Install or reinstall the bundled helper as a link in `~/.local/bin`. **Copy** supplies the PATH instruction. `cliLinkTarget` tracks ownership of the link. The local socket has its own same-account trust boundary, independent of the helper link. |
| Automation & Data · Settings files | **Import settings…** validates and replaces the settings document, keeping a backup of its previous state. **Export settings…** writes a copy. The same data operations are available through the CLI. OS consent, file-link ownership and the URL opt-in stay local. A save error appears in the Settings banner, with **Retry** for recoverable writes. |

## Controls

| Pane and section | Controls and persistence |
| --- | --- |
| Ring · Trigger | **Chord** records the side-specific modifier key codes in `trigger.keyCodes`. The default is left Control, left Option and left Command. |
| Ring · Gestures | `ring.directions` selects by flick. `ring.pointing` selects a slot by pointing. `ring.clickToSpan` extends a pointed span. `ring.scrollChangesColumns` adjusts density while holding the trigger. `ring.tapTilesWindows` runs Tile All Windows on an unmoved press and release, using the same saved splits and per-display group layouts as the menu command. |
| Ring · Directions | Each of the eight directions edits one member of `ring.wedges`. The order starts at Up and goes clockwise. |
| Ring · Size and zones | **Radius**, **Thickness**, **Point threshold**, **Top band** and **Bottom band** edit `ring.radius`, `.thickness`, `.flickDistance`, `.topBand` and `.bottomBand`. Radius and thickness derive the centre cancellation area. Valid geometry keeps all eight icon centres reachable by flicking. Bands apply to landscape pointing. |
| Ring · Ring keyboard | **Navigate the open ring with the keyboard** sets `ringKeyNavigation`. The key reference covers arrows, span extension, band changes, digits, column count, display cycling, applying and cancelling. |
| Shortcuts · Hotkeys | `hotkeysEnabled` gates global bindings. Add, edit, record, enable, clear and remove individual `hotkeys` entries. Groups are Windows, Columns, Displays, Cycles and Other. Each entry has its own stable `id`, `hotkey.keyCode`, `hotkey.modifiers`, `enabled` and `command`. The modifiers represent Control, Option, Command, Shift and Fn. Conflicts, paused state and missing cycle references are derived. |
| Shortcuts · Command editor | Commands may target an action, a column span and band, a named cycle, display selection or movement, tiling, split actions, column count, Undo or opening Settings or help. File import and export commands that came from older settings can be displayed but cannot execute from hotkeys. |
| Cycles | Add or remove named cycles, edit the `name`, choose a `display` (current, under the pointer, numbered or by ID), and add, edit, reorder or remove the ordered `steps`. Each step is a window action or a column span with band. Positive slot numbers count from the start (left or top), negative numbers from the other edge. The default left and right cycles target the current display. Renames update referring shortcuts. |

## Windows

| Pane and section | Controls and persistence |
| --- | --- |
| Displays · Connected displays | Each display has its own **Columns** (or **Rows** in portrait), **Gap** and **Padding**. The per-display profile in `displayOverrides[DisplayID.storageKey]` stores `columns`, `gap`, `padding`, the grid override flag `isUserOverride` and optional `groupLayout`. **Use Automatic** removes the entire override. Disconnected profiles stay in the settings file. When identical connected screens lack distinct persistent identifiers, Tessera uses automatic sizing and offers current-screen, pointer and numbered targeting. |
| Displays · Group tiling | **Group tiling layout** sets `groupLayout.preference`. **Automatic** tries a line then a grid. **Side by side** (or **Top to bottom** in portrait) uses one line in the display’s orientation. **Prefer a grid** tries a grid before a line for groups of three or more. Two windows use halves in the usual direction when they fit. Group capacity uses space after gap and padding. The Ring’s pointing grid has separate sizing. |
| Displays · Advanced group tiling | `groupLayout.minimumTileWidth` defaults to 640 pt (200–2400 pt) and `minimumTileHeight` to 400 pt (160–1600 pt). `maximumColumns` defaults to 8 (1–16) and `maximumRows` to 3 (1–4). **Full-height tile side** sets `fullHeightSide` for a three-window landscape grid with one full-height tile. **Restore Group Defaults** resets this display’s group options while keeping its other settings. |
| Displays · New displays | **Gap** and **Padding** set `defaultGap` and `defaultPadding` for every display that is still automatic. |
| Displays · Column sizing | **Minimum**, **Ideal** and **Maximum column width**, **Minimum portrait row height** and **Column limit** set `sizing.minColumnWidth`, `.idealColumnWidth`, `.maxColumnWidth`, `.minRowHeight` and `.maxColumns`. Portrait orientation reuses the column-width rule for rows. Minimum portrait row height tightens the row limit when it exceeds minimum column width. |
| Splits · Tiling | **Include covered windows when tiling** sets `tileIncludesCoveredWindows`. Both Tile commands use it to choose between all eligible windows or only those exposed on the display. Tile All Windows uses a saved split when it matches. Both commands use the display’s group options for their default layouts, and report capacity without moving the group if it won’t fit. |
| Splits · Learning and adjustment | **Learn from my adjustments** and **Resize neighbours to fill the display** set `learnSplits` and `splitReflowsNeighbours`. |
| Splits · Closing windows | **Fill the space when a window closes** sets `splitFillsClosedGap`. `splitOnMinimise` and `splitOnCloseKeepsRunning` choose whether the remaining windows re-tile or the space stays empty. |
| Splits · Opening windows | `splitTilesNewWindow` enables automatic room-making. `splitNewWindowScope` chooses tiled displays, also remembered app groups, or every display. `splitNewWindowWait` delays default placement by 0–60 seconds. **When a new window won’t fit in a row** (`splitJoinOverflowAction`) either keeps the existing group intact (default) or falls back to a multi-row grid when the display allows one; an unfittable join rolls back once without retrying. **Snap back immediately when a layout won’t fit** (`splitInstantRollback`) skips the glide animation when a group layout rolls back. Reserved slots and matching saved splits take precedence over the display’s group layout. |
| Splits · Restoring a split | **Restore last order** controls `splitRestoresOrder`. **Empty space when order changes** sets `splitGapPlacement` to keep an existing gap between the same two positions in the row or move it with its neighbour. It applies when Tessera keeps the current window order in a saved row or portrait column. Saved grids keep their exact slots. |
| Splits · Learned splits | Manage by connected or disconnected display. Filter by app, select or forget individual layouts, or confirm forgetting on a display or across all displays. `learnedSplits` stores `key.display`, `key.apps`, `slots` (each `bundleID` with normalised `rect.x`, `.y`, `.width` and `.height`), `updated` and optional `resizePreferences` observations (`slot`, `count`, `updated`). |
| Excluded Apps | Add a running app or choose an application, then filter or remove by bundle ID. `excludedBundleIDs` controls exclusions from Tessera interaction and automatic window decisions. |

## Presentation

| Pane and section | Controls and persistence |
| --- | --- |
| Appearance · Tessera windows | `appearance` changes Tessera's own windows. Match System follows macOS. Light and Dark are overrides. |
| Appearance · Theme | `themeName` selects Default, Minimal, Glass or a member of `customThemes`. Save the current look under a name or delete a custom theme. Editing built-in colours makes a custom copy. A theme contains a name, `ring` tint data, the preview snapshot and the swatches listed below. **Show on Screen** previews the Ring without moving a window. Motion remains independently adjustable. |
| Appearance · Ring | `ring.showRing`, `.showActionLabels`, `.iconStyle` (layout pictures or arrows), `.showBoundary` and `.frosted` control visibility, caption, icon style, pointing boundary and blur. `.showBoundary` wraps the stored optional `.boundary`. Hiding the Ring leaves its gestures available. |
| Appearance · Grid and hints | `ring.showGrid`, `.showColumnNumbers` and `.showPointingHint` control grid lines, numbering and the initial click-to-span hint. The latter two wrap `.columnNumbers` and `.pointingHint`. **Show the hint again** clears `ring.pointingHintsSeen`. |
| Appearance · Ring colours | **Ring**, **Ring tint**, **Lines and icons**, **Selected layout** and **Grid** edit `Theme.ring.fillHex`, `.ring.opacity`, `.ring.strokeHex`, `.accentHex` and `.ring.gridHex`. |
| Appearance · Preview and label colours | **Snap preview**, **Label**, **Label text**, **Outline of the current frame** and **Dimming** edit `Theme.previewHex`, `.labelHex`, `.labelTextHex`, `.outlineHex` and `.dimHex`. Dimming colour also affects the coach. |
| Window Preview · Preview | `preview.style` wraps the optional `preview.previewStyle`. Choose a tinted box, a window snapshot or the moving app's icon. Snapshot mode uses macOS Screen Recording permission. Also edit `preview.opacity`, `.borderWidth`, `.useWindowCornerRadius` and `.cornerRadius`. The window-matching option uses a standard 10-point macOS approximation. |
| Window Preview · Label | `preview.showLabel`, `.labelShowsSize`, `.labelShowsSlot` and `.labelPosition` control label visibility, contents and placement. Turning both content options off hides the label. |
| Window Preview · Around the preview | `preview.showNeighbours` and `.dimStrength` control dimming of windows the preview covers. `.showCurrentOutline` wraps the optional `.outlineCurrent` for showing the moving window's original frame. |
| Motion · Ring selection | **Animate Ring selection** controls the travelling selection marker and neighbouring layout lift. `ring.selectionMotionEnabled` wraps the optional `ring.selectionMotion`, which defaults on when absent from an older file. Turning it off or enabling macOS Reduce Motion keeps a stationary marker. |
| Motion · Snap speed | **Speed** presets (Instant, Snappy, Smooth, Fluid, Relaxed) and **Duration** edit `snapDuration` through `snapSeconds`. The custom range is 0–1 second. |
| Motion · Preview morph | `preview.morph` gates animation between selections and `.springResponse` controls its response, 0–0.4 seconds. Reduce Motion overrides window glides and preview animation. |
| Feedback · Messages | `showHUD`, `hudPosition` and `hudSeconds` control messages and shortcut confirmations. |
| Feedback · Preview Shortcut | Shows an example of the confirmation when messages are on. |
| Feedback · Spoken feedback | **Announce the selection with VoiceOver** sets `announceSelection`. The Ring posts distinct preview labels while VoiceOver is enabled. |
| Feedback · Tips | `help.autoShow` and `.dimScreen` control automatic coach cards and backdrop dimming. **Show Tips Again** clears `help.seenMoments`, which records the types of card already shown. Coach history for **What Just Happened?** is in memory. |

## Updates and About

- **Updates** shows Last checked, Check Now, update availability and a reopen warning when the running build was replaced. `updates.checkAutomatically`, `.interval`, `.installAutomatically` and `.includeBetas` control checks, frequency, installation and channel. Frequency offers Daily, Weekly, Fortnightly and Monthly. Defaults are weekly checks on, automatic install off and betas off. Sparkle owns check time and update session state.
- **About** shows version and build, copyright and project links. **Copy version** is an action. It has no settings fields.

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
| Runtime state | Search text and selection, recorder state, window history and Undo, split membership by Space, temporary overlays, connected display geometry and the help journal are session-only. |

The native app and CLI target macOS 15 or later. Apple Intelligence search additionally requires a build with Foundation Models support and an available on-device model on macOS 26 or later. This routing describes the checkout. Beta.34 used the previous pane layout and Sparkle 2.10.0. This checkout pins Sparkle 2.10.1 and exercises a beta.34 export with a schema compatibility fixture.

## Search and resets

- Search routes use the [settings catalog](../Packages/TesseraCore/Sources/TesseraCore/Search/SettingsCatalog.swift) and the matching SwiftUI anchors. A pane route may cover a collection, such as Cycles or Excluded Apps. Temporary alert actions, individual cycle steps, user theme names and per-app records are edited from their section.
- Per-display search goes to the first connected display's matching control. Other displays remain accessible in Displays. Learned-split management requires a saved layout.
- Search switches are limited to simple Boolean controls with the same gating as their pane. Actions, permission grants, login registration and theme-backed controls open their home instead.
- The current context determines availability. The menu bar and message master switches gate their own subcontrols, pointing gates pointing-only features, split learning gates automatic layout options, and automatic update checks gate frequency and automatic installation.
- Restore Defaults is pane-scoped. The reset details below describe what is written.

| Pane | Reset scope |
| --- | --- |
| General | Login registration, Apple Intelligence search and menu bar settings. Restores the default floating Settings window. The login item is changed through macOS. |
| Ring | Chord, gestures, wedges, geometry and keyboard navigation. Ring appearance and Ring selection motion stay in their own panes. |
| Shortcuts | Restores stock bindings and keeps user-added ones. Re-enables global hotkeys. |
| Cycles | Restores the stock left and right cycles. Shortcuts that refer to a removed cycle stay visible and are disabled. |
| Displays | Clears all saved display overrides and resets automatic gap, padding and sizing. |
| Splits | Resets learning and automatic-layout policy. Keeps learned layouts, which have separate Forget actions. |
| Excluded Apps | Clears the excluded bundle ID list. |
| Appearance | Returns Tessera windows to Match System, selects the default palette and restores Ring look controls and pointing-hint history. Keeps saved custom themes and the active Window Preview settings. |
| Window Preview | Resets preview styling, label and surroundings. Updates the selected custom theme's saved preview styling and keeps the palette and motion settings. |
| Motion | Restores the default Ring selection animation and snap duration. Restores the selected theme's preview morph and response values. |
| Feedback | Resets messages, VoiceOver selection announcements and tip options. **Show Tips Again** resets tip history separately. |
| Updates | Resets update check, installation and channel preferences. |

Automation & Data and About have independent actions rather than a generic pane reset. The URL switch, CLI installation and OS permissions are managed separately from settings-file replacement.
