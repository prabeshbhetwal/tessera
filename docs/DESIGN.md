# Design

Tessera is a native SwiftUI macOS app. Settings uses semantic system colours, type and controls. The Ring and window preview use the active Tessera theme.

## Visual Theme

Settings uses Tessera’s own floating panels for navigation, controls and contextual visual previews. The sidebar places General at the top, followed by Controls, Windows, Presentation and System, with About on the clickable Tessera brand footer (**⌘0**). Existing ⌘1–9 assignments follow their panes (⌘9 opens Motion & Feedback). Window Preview, Updates and Advanced use sidebar or search navigation. Appearance retains the `overlay` key and Advanced retains `automation` for search anchors and saved navigation. The interface uses Australian English. Command identifiers keep their existing spelling. See the [Settings map](SETTINGS-MAP.md).

The signature is the overlay: a vibrant material ring and a lifted preview frame, the one place Tessera looks like itself rather than like a form.

## Colour

- Surfaces, text and separators: system semantic colours only (`windowBackground`, `.primary`, `.secondary`, `.separator`, `.quinary`).
- Accent: the user's system accent (`Color.accentColor`). Used for selection, focus rings, the live wedge in diagrams and the primary button. Never decoration.
- Pane icon tiles pair solid system tints with white SF Symbols. Each sidebar entry also has a pane name in text or a tooltip and a VoiceOver label in compact mode.
- State: `.green` for granted permissions, `.orange` for warnings. Always paired with a symbol and text.

## Typography

System font (SF Pro) throughout. One family.

| Role | Style |
|---|---|
| Onboarding title | `.largeTitle` bold / `.title` bold |
| Pane header | `.title2` semibold |
| Body, controls | `.body` |
| Captions under controls | `.caption`, `.secondary` |
| Key names, sizes, counts | `.monospaced` or `.monospacedDigit()` |
| Keycaps | `.callout` rounded medium |

## Components

- `PaneHeader`: icon tile, pane title, one line of purpose (at most 8 plain words). Top of every pane except About.
- `PaneIcon` draws a rounded tile with a solid tint and white SF Symbol. The expanded sidebar uses 18 pt, the compact rail 20 pt, and the pane header 40 pt.
- `KeycapRow` / `Keycap`: modifier and key names drawn as keycaps; used for the trigger chord.
- `RecorderField`: shared focusable field for chord and hotkey recording. Space or Return records, Delete clears, Esc or a click elsewhere cancels.
- `SliderRow`: labelled slider with its value right-aligned in monospaced digits.
- `Caption`: secondary explanatory text under a control.
- `InfoHeader` / `InfoButton` (`Tessera/UI/InfoButton.swift`): a section header with a small borderless ⓘ at its trailing end. Click or Space opens a popover of 1–3 short sentences. VoiceOver label "About <section>". Not every section gets one; only those that need explaining.
- `ResetSection`: trailing "Restore Defaults" button, last section of each pane, with an optional line saying what is kept. Its confirmation always says what will be lost. It is the only reset verb in the app.
- Menu bar glyphs (`MenuBarGlyph`): Tessera's own template pictures, never SF Symbols, in the app icon's flat-tile language: Tiles (the app icon's 3×2 grid, default), Badge (the app icon as a solid card with the tiles cut out), Slot (3×2 with one open tile), Mosaic, Ring (eight wedges round a centre dot), Split, Columns, Quarters. Drawn on an 18 × 18 pt canvas with every tile edge on a whole point and 2 pt gaps, so they stay sharp on 1x displays. States are cut out of the chosen glyph, never swapped for another picture: a pause disc at the bottom-right while hotkeys are paused, a dot at the top-right while an update waits. Only missing Accessibility replaces the glyph, with the orange warning triangle. The General pane's picker shows the same images.
- `DirectionDial` renders the same `RingLayer` and Ripple + Orbit timing as the live overlay. In Ring › Directions, click a wedge or use ← and → to choose what to edit. The drawn dial's annulus accepts pointer input. A separate outline marks the direction being edited while another is under the pointer. Sample Rings take their frosted backdrop from the theme's fill, like the live Ring, never from the window's light or dark appearance (`DialMaterial`). The inspector follows the selected direction. **Show on Screen** uses the configured layout of the Right wedge.
- The live Ring uses glyph silhouettes for the `.hudWindow` material mask, with theme tint and an accent fill or arrow. The open orbit marker sits outside the selected glyphs. Grid lines use a contrasting halo. The outline of the window about to move is 2.5 pt dashes on a solid band of the opposite shade, drawn just inside the window's edges, so it reads on any wallpaper. A neighbour that will make room gets a 1.5 pt line and a faint tint in the preview colour, with no label or motion, so the destination stays the strongest shape. It clears as soon as the windows around it change. A window dragged by hand uses the same preview without the Ring: the destination is filled and labelled (“756 × 1064 · Swap with Notes”), and the other window’s new place gets the neighbour’s line. There is no dashed outline, because the window is under the pointer. Nothing shows until letting go would do something. Reduce Transparency drops the tint; Increase Contrast thickens both lines. The HUD uses material in a capsule.
- The coach card sits beside the windows it describes on a dim with those windows cut out. The card takes clicks and the dim stays click-through. The dim uses **Appearance › Theme › Customise colours › Dimming** and **Window Preview › Around the preview › Dim strength**. The spotlight and try-it seam use the theme accent. Reduce Motion pauses the seam's pulse and keeps the 0.2 s cross-fades. Choosing **Motion & Feedback › Tips › Dim the screen behind tips** controls the dim. The try-it step can still show its seam on a clear layer.
- Diagrams (`MiniGrid`, `ZoneDiagram`, `PreviewSample`): `Canvas` drawings on a `.quinary` rounded panel, accent for the live element.
- `FlickDemo` plays the gesture on the real Ring layers (`DirectionDial`), so setup never shows an older look than the one people get.

## Layout

- The Settings window normally measures 1100 × 740 pt and fits smaller screens. AppKit remembers its position. With **General › Settings window › Keep Settings on top** enabled, the window uses AppKit's `.floating` level so it stays above standard windows. The option starts enabled and switches to `.normal` when turned off. The compact title bar (`.unifiedCompact`) places the sidebar button (⌃⌘S) beside the window buttons and centres the search field. The field caps at 320 pt and narrows with the window. The window title remains available to the Window menu and VoiceOver.
- The shell has separate inset panels for navigation, controls and contextual visual previews. Each has rounded edges and a subtle border and shadow. Navigation uses regular material. The form and preview use the semantic control background. Navigation scrolls independently. Drag its edge to set a width up to 280 pt or switch to the 56 pt icon rail. The shell remembers the chosen width and presentation. It uses the rail automatically when the form and preview need room. Both presentations use the same pane order and keyboard focus. Press ↑ or ↓ to move between panes. The Tessera icon at the foot opens About and shows the name and version in the expanded panel.
- Only Ring, Cycles, Displays, Splits, Appearance, Window Preview and Motion & Feedback reserve a Live Preview panel. The remaining forms use the available width. Informational controls keep their help and search anchors. On visual panes, Live Preview docks on the right from 760 pt and uses a drawer below that width. **⌥⌘P** shows or hides either presentation. The sidebar uses the same width across panes. It switches to icons when names would leave less than 412 pt for the editor. The inspector follows the selected setting from pointer hover, clicks, value changes or search. Its native Ring stage, sandboxed window layouts and effect examples use current settings and local sample state. Motion & Feedback plays its Ring, snap and preview-transition examples automatically. The sidebar surface and its inset hover, selection and keyboard-focus plates use concentric continuous corners.
- Search results open beneath the field in a raised panel, up to 440 pt wide. Results name their pane and highlight the matched text. Navigation by ↑, ↓, Return and the pointer opens the matched setting and keeps the query. Clicking elsewhere folds the results away. Esc clears the query. Where available, simple Boolean controls can be flipped by click or ⌥Return. The panel uses a short spring, or a fade with Reduce Motion.
- Text is short. A pane header line is at most 8 plain words. Section footers (`Footer`, under the rounded group, never rows inside it) are only for warnings and live state (hotkeys paused, a login item that needs approval, a missing permission). Explanations go in an ⓘ (`InfoHeader`) at the trailing end of the section header. Inline captions are only for live validation (a name already taken, a hotkey conflict). A button whose effect isn't obvious from its label may carry a `.help` tooltip.
- Put an action on the thing it acts on: About's copy icon (`doc.on.doc`, a tick for about 2 s after copying) sits beside the version line rather than in a separate button.
- Sliders never show tick marks; `SliderRow` rounds to its step in the binding.
- **Appearance › Tessera windows** offers Match System, Light or Dark for Tessera's own windows, chosen from window thumbnails.
- Forms: `.formStyle(.grouped)`; one `Section` per idea, sections in order of how often they are changed. Exception: a pane whose main job is a status and one action (Updates) puts that first, as System Settings › Software Update does.
- Menu bar menu (`MenuBarMenu`): status, undo, redo and explain, arrange (Tile All Windows, Restore My Desk, Layouts, Snap Front Window, Columns), automatic tiling, then Settings and Quit, with a separator between groups. What shows is decided before the menu opens. A later answer may only enable an item or change its text; it never adds, hides or moves one. Redo Last Move follows Undo Last Move and is greyed, never hidden, when there is nothing it can redo.
- Onboarding uses a fixed 600 × 500 window with a centred hero, a 440 pt body column, and a footer with progress and actions. After Accessibility, the user practises a real snap and undoes that move. A window that was already in place gets a retry hint. **Skip Practice** and **Skip Undo** let users leave the lesson. Closing early keeps **Finish Setup…** in the menu. Automatic tiling and login preferences are available in Settings.
- Spacing scale: 4, 8, 12, 16, 20, 24, 36.

## Customisation rule

Every behaviour the user can see has its own switch, and switches never change each other.
- **Ring** groups Trigger, Directions, Gestures, Drag to snap, Ring keyboard, and collapsible Size and gesture zones. The last section sets radius, thickness, point threshold and landscape pointing bands. Its Restore Defaults resets behaviour, drag to snap and keyboard navigation. Where macOS’s own window tiling is on, Drag to snap stands aside, and its footer says which edges and which System Settings switches. Ring appearance and motion have their own panes.
- **Appearance** contains Tessera windows, Theme (with **Save as Theme…** sheet and collapsible **Customise colours**), Ring (including **Show on Screen**), and Grid and hints. **Show on Screen** previews the layout associated with the Right wedge. Its Restore Defaults preserves saved themes and Window Preview controls.
- **Window Preview** contains the fill, opacity, border, rounding, label contents and placement, neighbouring window dimming, the current frame outline and the outline of where neighbours will move.
- **Motion & Feedback** houses Ring selection, Snap speed (with collapsible **Custom duration**), Preview transition (**Transition duration**), Messages, Tips and Spoken feedback. Animate Ring selection controls Ripple + Orbit independently of both window glides and preview transitions.
- **General** contains Startup, Settings window and Menu bar (with collapsible **Customise menu items**). Startup controls launch at login. Settings window contains **Keep Settings on top** and (on macOS 26+) Apple Intelligence search. While shortcuts are paused, the menu’s **Resume Shortcuts** item turns them back on and the icon shows its pause badge.
- **Advanced** (under System) contains the local URL automation switch, command-line tool and JSON settings files. See the [Settings map](SETTINGS-MAP.md) for persistence and reset scope.
- Updates: Last checked and Check for Updates first; then Automatic updates (check automatically, frequency, download and install automatically, betas); Restore Defaults. While the app on disk is not the build that is running (rebuilt or replaced while open), checks are refused and a warning row under Last checked says to reopen Tessera. The one Settings home for updates: About shows the version (with a copy icon beside it) and links only, and the menu bar's Check for Updates… is the other way to check.
- Splits: Learning, with Swapping windows in a section of its own because it works without learning, then Learned splits as one row per display (display icon, name, “Not connected” when it is, count, Manage…) and Forget All…; “Nothing learned yet” is the section footer. The pane stays short with any number of displays. Manage… opens a 540 × 460 sheet for that display: search by app, rows with up to four app icons, names and date, a ⊖ per row (Delete forgets the selection; more than one asks first; selection drops rows the search hides), Forget All on This Display… (confirmed), Done (Return), Esc closes. The sheet closes when its display has no splits left.
- Splits, after Learned splits: **Named layouts** then **Restore My Desk**. A layout row is up to four app icons, the name, and a caption with its window count, shortcut and any missing display; **Apply** is the one visible button and the rest sit in its **⋯** menu. Naming uses one small sheet that says at once why a name can’t be used. Updating, deleting and forgetting ask first. The result of a button here appears as the section footer, and VoiceOver hears it. Restore My Desk stays one button: its caption says how many arrangements there are and when the newest is from, and its message says which one it went to ("Desk from 9:40 am: …", with the day when it isn’t today). A name too long for its row has a tooltip.
- Messages for both count windows and give the reason in plain words: "7 of 8 windows back in place · 1 skipped: Preview isn’t open". One or two short reasons fit; otherwise only the count shows and **What Just Happened?** lists them. Tessera never guesses which window was meant, and never says it moved one that it didn’t.
- Shortcuts: a master hotkeys switch above the per-hotkey switches.
- Theme colours are edited through `SettingsModel.editTheme` / `themeColor`: a built-in theme is copied to "Custom" first and never changed itself.
A new setting only needs a default value in `TesseraSettings` (or a nested struct, or `Theme`): `SettingsMigration` fills missing keys in older files, including inside each custom theme.

## Motion

The live overlay and direction picker use `RingMotion`. The selected glyph pulses before settling at 116%, and neighbouring glyphs pulse about 52 ms after selection. A short accent arc follows the shortest turn in about 280 ms and leaves a brief trailing trace. Turning off **Motion › Animate Ring selection** or enabling macOS Reduce Motion uses the accent and a stationary marker. The Ring caption changes immediately. Grid selection clears the direction motion. Window snap duration and preview morph are independent.

Reduce Motion also makes the Settings sidebar switch instantly, pauses the onboarding flick demo and the coach seam, and replaces the search panel's spring with a short fade. The coach card and dim keep their cross-fades.

## Ring feedback

The icon-only direction palette was approved on 5 October 2026. Preserve this visual direction in follow-up work unless a new design is requested.

- The Ring uses bare window-layout glyphs with a shared optical aspect ratio and stroke. `RingGeometry` supplies the silhouettes to the live overlay, material mask and Settings diagram. Selection uses the configured gesture angles and thresholds independently of the motion.
- Inactive destination fills are subdued; the selected destination gains the accent and a stronger outline. The centre is a tiny origin marker. During grid selection, the other icons recede and one unframed display glyph shows the span or portrait rows.
- A stationary two-line caption names the selected action or columns and explains release, Return and Escape. It stays readable while the dial recedes in grid mode and remains within the originating display's bounds.
- Initial state invites selection; returning to the centre after moving explains cancellation. A stationary tap advertises tiling only when that behaviour is enabled and the gesture is still eligible.
- Successful hotkeys show a compact material receipt with a single layout glyph (or checkmark) and the completed action. Failures use the existing message path. Rapid hotkeys cannot display an older completion over a newer command; opening the interactive Ring clears the receipt.
- **Appearance › Ring › Action name and input hints** controls the caption. **Motion & Feedback › Messages** controls shortcut receipts. **Motion & Feedback › Messages › Preview Shortcut** shows a sample receipt.
