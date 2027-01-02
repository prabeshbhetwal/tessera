# Changelog

All notable user-facing changes to Tessera are documented here. Release notes for each version are published from this file to both GitHub Releases and in-app updates.

## [Unreleased]

## [0.2.0-beta.57] — 2027-01-03

### Added
- You can help fix crashes and slowdowns: turn on **Send crash and performance reports** in **Settings › General**. Reports are off unless you do. They leave out window titles, other apps’ names, file names and your settings. [Privacy](https://github.com/prabeshbhetwal/tessera#privacy) lists what they hold.
- **Send Feedback…** in the same place sends a note to Tessera’s developer. It shows while reports are on.

## [0.2.0-beta.56] — 2027-01-02

### Fixed
- Dropping a tiled window onto another, or on a screen edge, is no longer ignored when macOS reports the move a moment late.
- When you resize a tiled window, Tessera asks a neighbour that won’t change size twice, then leaves it alone. If an app is slow to answer, Tessera checks again instead of treating the group as broken up.
- Switching Spaces just after a minimised window closes no longer makes Tessera expect that window back.
- **Undo** skips moves in apps you’ve since excluded and undoes the move before them. It also gives slow apps a moment to finish moving.
- The Ring no longer opens while you’re dragging something, such as holding Option to copy a file. Locking your Mac or putting it to sleep with the trigger held no longer leaves it stuck.
- Pressing **=** or **-** while you point now changes the columns on the display under the pointer.
- With an auto-hiding menu bar on a MacBook with a notch, windows now stay below the notch.
- One damaged item in your settings file no longer stops the other items around it from being updated or repaired.
- Opening Tessera from its disk image no longer redirects the command-line tool to that temporary copy.

## [0.2.0-beta.55] — 2027-01-01

### Changed
- First-time setup walks you through snapping a real window and restoring it. Use **Undo Move** or your usual Undo shortcut. If you have no window open, setup can open Finder.
- You can skip either practice step or pick up where you left off with **Finish Setup…**. Automatic tiling and launch-at-login choices are in Settings.

## [0.2.0-beta.54] — 2026-12-31

### Fixed
- When a tiled window closes behind another window, Tessera can now wait up to 40 seconds for the space to clear and then fill the gap. Moving a tile yourself or choosing a new layout cancels the repair.
- Closing several windows in quick succession or waiting for a slow app to respond is less likely to leave an empty tile. **What Just Happened?** can explain why Tessera left a gap.
- Snapping a window to another display now also repairs the space it left behind when your settings allow it. **Undo** restores both displays together.
- New windows can fit alongside a space you kept for a minimised window. Tessera also avoids learning temporary gaps as part of your usual layout.

## [0.2.0-beta.53] — 2026-12-31

### Fixed
- **Remember Split** with a single window on screen now updates that app’s last-window layout on the display, so closing other windows, **Tile All Windows** and (when **Apply when opening alone** is on) reopening the app alone all return it to the size and position you saved.
- Single-window layouts already saved with **Remember Split** now take effect when other windows close and appear accurately in **Settings › Displays › Last-window preferences**.
- **Tile All Windows** with one window on screen now respects your saved last-window layout, **Keep in Place** choice and display default instead of expanding the window to fill the screen. **Tile Evenly** still fills the display while keeping your saved preference.
- **Forget This Split**, **Last Window › Forget Preference** and forgetting a single-window entry in **Settings** now clear the preference everywhere so an older size cannot come back.
- Legacy single-window splits no longer skew multi-window resize restoration or prevent Tessera from restoring stacked multi-window groups at startup.

## [0.2.0-beta.52] — 2026-12-30

### Changed
- The **Drag to snap** example in Settings now matches the real preview, with no dashed outline.

### Fixed
- **Restore My Desk** no longer goes back one arrangement too far when you choose it right after dragging a window.
- After your Mac wakes or a display changes, **Restore My Desk** no longer remembers a place a window only partly reached.
- **Restore My Desk** says you’re at the oldest desk only when every window is back in its place.
- When **Redo Last Move** needs a second press to finish, one **Undo** now takes it all back.
- **Redo Last Move** no longer gets stuck on a window you’ve closed.

## [0.2.0-beta.51] — 2026-12-30

### Added
- **Named layouts:** save where your windows are under a name, such as Writing or Meeting, then put them back from **Layouts** in the menu bar or with a shortcut. Save and manage them in **Splits › Named layouts**.
- **Restore My Desk** puts windows back where they last settled on the displays you have connected. It only runs when you choose it, from the menu bar or **Splits**, and leaves alone any window it isn’t sure of. Choose it again to go back further.
- **Redo Last Move** (⌃⌥⇧Z) puts back what you just undid. If you already use those keys in Tessera, your shortcut stays as it is.

### Fixed
- Tessera now stops filling a gap when you drop another window on a screen edge, so the drop is less likely to be ignored.

## [0.2.0-beta.50] — 2026-12-29

### Added
- Drag a tiled window onto another to swap them. **Undo** puts both back. Turn it off in **Splits › Swapping windows**.
- **Drag to snap:** drop a window at a screen edge or corner to place it there. It’s off until you turn it on in **Ring › Drag to snap**. Where macOS already tiles windows at an edge, macOS goes first.

## [0.2.0-beta.49] — 2026-12-29

### Added
- The Ring now outlines the window that is about to move, so you can see it before you let go. When its neighbours will make room, a fainter outline shows where they will go. Switch either outline off in **Window Preview › Around the preview**.
- **Pause Automatic Tiling** in the menu bar menu stops Tessera tiling by itself until you turn it back on or quit. Your own snaps and tiles still work.
- **Don’t Tile**, in the same menu, leaves the app in front out of automatic tiling.

### Changed
- First-time setup now teaches you with a real window: flick it, see where it went, and undo it. You can close setup at any point and pick it up again from **Finish Setup…** in the menu.
- New installs leave your windows where they are when apps open and close, until you choose otherwise in setup. If you already use Tessera, your settings stay as they are.
- The menu bar menu is grouped and easier to scan, and nothing in it moves while it’s open. **Last Window** and **Undo and Don’t Auto-Tile** are now at the end of **Snap Front Window**.
- **Columns** in the menu changes the display it showed, even if another window comes to the front first.

## [0.2.0-beta.48] — 2026-12-29

### Added
- **What Just Happened?** now covers Ring and shortcut snaps, cycles, rebalancing and Undo, and shows how long ago each happened. It also says why a command stopped, and offers Undo only when it will work.
- Tessera asks what to do if your settings can’t be saved when you quit. You can keep Tessera open or quit without saving.
- If Tessera’s keyboard and mouse access stops working, **Fix Permission** appears in the alert and in **General**.

### Changed
- A fast flick on the Ring now always follows its direction, however far you move. Slow down or pause to pick a column.
- Tessera waits until you let go of the mouse before it moves windows on its own.
- Splits you keep with **Remember Split** are never dropped to make room for others. If all 50 places are taken, Tessera asks you to forget one.
- Remembered splits follow changes to your gap. Splits saved before this version do so once you save or adjust them again.
- If a space can’t be filled after a few tries, it stays open instead of filling much later.
- Column changes made while the Ring is open are saved only when you apply them.
- Tessera does less in the background when your Mac is idle or locked.

### Fixed
- Remembered splits with narrow windows come back when you open apps or start Tessera.
- Dragging a divider too far no longer makes windows overlap.
- Closing a window no longer leaves the remaining windows unwatched, or undoes a change you made by hand while the space was waiting to be filled.
- Tessera avoids covering windows it can’t read, such as those of an app that has stopped responding.
- **Undo** no longer skips a position when you snap a window while an earlier Undo is waiting for a slow app. Undoing several Tiles in a row also puts remembered splits back correctly.
- **Undo** says when a newer command or a display change stopped it, instead of blaming the app.
- **Remember Split** works again after you even out the same windows, and undoing an interrupted Tile no longer turns off a split you chose to remember.
- The Ring opens only for the exact keys you chose, and closes if you lock your Mac, switch users or change displays.
- Column shortcuts follow your keyboard layout, and accept plus, equals and minus on the keypad.
- Settings search finds everyday words such as “halves”, “quarters”, “mouse”, “sound” and “don’t tile this app”.
- **Choose App…** adds the app you pick.
- Settings no longer covers System Settings or permission requests, and the Dock icon brings unfinished setup back.
- Clicking elsewhere stops a shortcut recorder, and tips close when you switch Spaces, disconnect a display or put your Mac to sleep.
- Ring previews in Settings are easier to see in light mode.
- **Restore Defaults** says what will be lost in every section, and turning Pointing back on keeps your Ring size.
- Settings changed outside Tessera are no longer overwritten, and settings from newer versions survive editing, exporting and importing. Importing keeps an exact backup of what you had.
- Tessera repairs unusable Ring triggers, duplicate cycle names and damaged app exclusions in a settings file.

## [0.2.0-beta.47] — 2026-12-27

### Changed
- **Understand searches with Apple Intelligence** is now off until you turn it on in General › Settings window. A choice you already made is kept, and local search works without it.
- Tessera’s download is about a third smaller, and the app takes about half the disk space.
- The Ring responds more smoothly as you move the pointer, including near display edges.

### Fixed
- Tessera restores saved splits more reliably after minimising windows, switching Spaces or reopening a window from the menu bar.
- Rebalancing respects the configured minimum tile size and the display's tiling limit.
- Search, shortcut summaries and display pickers update when a display is connected, disconnected or renamed, or when imported settings name a display.
- A slow Apple Intelligence answer no longer replaces results that changed while it was thinking.
- The Apple Intelligence switch in search results can be turned on without visiting General first, and an earlier search's picks no longer come back when you return to it.
- App names and icons in Settings update when you come back to Tessera after installing, updating or removing an app.
- Dragging a handle in an expanded Ring or Displays example ends cleanly when you press Esc, switch apps or the drag is interrupted, and the setting saves once.
- **Launch at login** and the command-line tool controls show their real status after changes in System Settings, and wait for the current status instead of showing a stale one.
- Kept the miniature Ring caption readable in **Motion & Feedback** when **Reduce Motion** shows Before and After previews side by side in narrow windows.
- **Cycles** Live Preview and VoiceOver now name columns counted from the right the way the editor does, such as “Column 1 from the right”.
- Settings search no longer lists unrelated settings for a word with a synonym, such as **Top band** for “help”.
- Upgrading a settings file from the first Tessera releases keeps values this version doesn’t recognise.
- Settings stays responsive while dragging sliders, and saves the value once the drag ends.
- The command-line tool connects again when Tessera is quit and reopened quickly.
- `tessera --version` prints the version when the tool runs from your PATH.
- A command-line request that times out is stopped if it hasn’t changed anything. If it has, it finishes, and the message says to check the result.
- Many command-line requests at once can no longer tie up Tessera or let a second copy take over its connection.

## [0.2.0-beta.46] — 2026-12-20

### Fixed
- Settings keeps its sidebar stable when switching panes. Preview styles, cycle controls and window rules stay readable in smaller windows.
- Search highlights the action Return will open, finds shortcuts and permissions, and offers only relevant keyboard hints.
- Live Preview follows the selected display and window style. Press **⌥⌘P** to hide or show it, or expand an example for a closer look.
- Adding a shortcut reveals its recorder. Removing a shortcut asks for confirmation, and leaving an unfinished cycle shortcut no longer saves an empty entry.
- Settings explains what resets change and clarifies automatic spacing, motion timing, exclusions and permission status.

## [0.2.0-beta.45] — 2026-12-20

### Added
- Choose how the last window fits each display, including a centred third on an ultrawide and full width on a laptop.
- Opt in to remembering manual moves and resizes for each app on each display. Tessera can also restore the layout when the app opens alone. These preferences are separate from saved splits.
- Use the **Last Window** menu to centre a window, remember its placement or keep an app in place. **Undo Automatic Expansion** restores the previous frame.

## [0.2.0-beta.44] — 2026-12-13

### Fixed
- Closing a tiled group down to a single window now expands that window cleanly to fill the display instead of shrinking it to an old multi-app width or restoring a gapped single-window layout.
- Tessera no longer watches or learns single-window splits after closing neighbours or tiling one window, preventing stray solo entries from accumulating under **Settings › Splits**.
- Reopening apps that hide their window in the menu bar or tray (such as UniSync, Slack or WhatsApp) now tiles them reliably alongside open windows instead of leaving them untiled.

## [0.2.0-beta.43] — 2026-12-12

### Added
- Universal macOS 15+ builds (Apple Silicon and Intel) for both Tessera and the bundled `tessera` command-line tool.
- Added **Remember Split**, **Forget Split** and **What Just Happened?** actions to Shortcuts, added **tile all windows**, **forget split**, **explain** and display targeting to AppleScript, added `--version` and **Uninstall** for the command-line tool, and added a dynamic cycle picker to **Run Cycle** in Shortcuts.
- Added vertical **↑ / ↓** and **⇧↑ / ⇧↓** row navigation in the open Ring on portrait displays, plus live **Rows** wording in menus and confirmations.

### Changed
- Streamlined the Settings sidebar into 12 panes across four task groups, moving **Advanced** (command-line tool, URL automation and settings backups) under **System**, merging **Feedback** into **Motion & Feedback**, aligning **⌘5–⌘7** with sidebar order, allowing the Settings window to resize, and placing **About** solely on the clickable brand footer (**⌘0**).
- Tucked power-user controls behind collapsible sections in **General** (menu items), **Appearance** (theme colour customisation and a **Save as Theme…** sheet), **Ring** (size and gesture zones), **Displays** (automatic column sizing), **Splits** (edge-case window rules with compact menus), and **Motion & Feedback** (custom snap duration). Searching with **⌘F** still finds every setting and expands its section automatically.
- Removed the optional Screen Recording step from first-run setup (now four steps) and replaced permanently disabled controls and technical jargon with plain Australian English across Settings, alerts, menus and validation messages.
- Unified **Shortcuts** terminology across menus and Settings (including one-click **Resume Shortcuts** in the menu bar and **Enable global shortcuts**), renamed **Preview transition** and **Transition speed**, and moved **Show on Screen** into **Appearance › Ring**.
- Improved Accessibility across floating overlays and Settings: consistent **Reduce Transparency**, **Increase Contrast**, **Reduce Motion**, light/dark **Appearance**, VoiceOver Ring open announcements, and visible keyboard focus indicators on the About footer.
- Promoted frequently used learned splits when tiled so daily layouts stay remembered, minimised travel distance when tiling 5+ windows in grids, and pruned old automatic settings backups to the newest 10.

### Fixed
- Global shortcuts and the Ring trigger now work reliably with Universal Control, Screen Sharing, virtual keyboards and macro pads.
- Fixed rapid HUD confirmations vanishing mid-fade, prevented HUD messages and shortcut receipts from overlapping, clamped captions and preview labels clear of the Dock, camera notch and narrow screen edges, and hid frosted boxes behind bare arrow glyphs.
- Fixed smooth tiling of multiple windows belonging to the same browser or app, cleaned up background observers and timers when paused, and surfaced permission issues immediately in the menu bar icon and first-run setup.
- Fixed Apple Intelligence settings search bouncing local results while typing or hanging without a timeout, hid the macOS 26 search option on macOS 15, prevented crafted links from showing arbitrary text on screen, and automatically repaired restrictive settings-folder permissions for the command-line tool.
- **Border width** now displays half-point values accurately (such as `1.5 pt`), percentages omit stray spaces (`50%`), and display usable resolutions include `pt`.
- Renaming a cycle in **Cycles** now edits freely without discarding in-progress input or sharing validation messages across cycles, and displays its target monitor by name instead of an internal storage key.
- Disabled **Empty space when order changes** while **Restore last order** is active, hid inactive reset actions when there is nothing to clear, disabled **Undo Last Move** when there is nothing to undo, and stopped showing an update spinner when Tessera needs to be reopened.

## [0.2.0-beta.42] — 2026-12-10

- Rebalance remaining windows automatically when snapping a window with the Ring or a shortcut — auto-pairing a neighbour into the opposite corner on 3+ windows, leaving a clean open corner on 2 windows for the next app to slot into, keeping stacked columns intact, and chaining every subsequent move without empty gaps.
- Fixed empty corners left behind when closing a corner window or closing beside a half-height corner, and ignored stale gapped saved splits so blank corners no longer return.
- Added **Rebalance neighbours after snapping**, **Rebalance on** (*Tiled displays only* or *Every display*), **Learn splits from Ring and shortcut snaps**, and **When a corner window closes** (*Expand the stacked window* or *Restore the saved split*) under **Settings › Splits**, with Live Previews and Undo split-learning rollback.
- Clamped per-display **Maximum tiling columns** and **Maximum tiling rows** under **Settings › Displays** to each screen’s realistic capacity with plain-English readouts, and generalised mixed full-height + stacked grid layouts to any partially filled two-row grid (such as 3 in 2×2, 5 in 3×2, or 7 in 4×2).
- Added **Never auto-tile** under **Settings › Excluded Apps** (so floating utility or dictation apps stay out of automatic tiling while still working with manual Ring snaps) and a dynamic **Undo and Don’t Auto-Tile <App>** menu bar item right under **Undo Last Move**.

## [0.2.0-beta.41] — 2026-12-07

- Fixed an automatic-join retry loop where opening a window that could not fit in a single row (such as System Settings or another minimum-width-constrained app) caused tiled windows to glide and roll back repeatedly; Tessera now rolls back cleanly once and stops retrying.
- Added **When a new window won’t fit in a row** under **Splits › Opening windows**, letting you choose between keeping the current group intact (default) or automatically arranging the group in a multi-row grid when the display supports one.
- Added **Snap back immediately when a layout won’t fit** under **Splits › Opening windows** to skip the rollback glide animation whenever a group layout cannot fit.

## [0.2.0-beta.40] — 2026-12-07

- Closing a corner window or full-height side of a two-dimensional split now expands its remaining neighbours to fill the vacated space instead of leaving the gap empty.
- Closing the bottom half of a vertical stack on a landscape display restores along the vertical axis so the remaining window expands to fill the screen height.

## [0.2.0-beta.39] — 2026-12-03

- Choose a group tiling layout for each display in Settings. Set minimum tile sizes, maximum rows and columns, and the full-height side for three-window stacks.
- Live Preview shows the selected display’s layout and how many of 2–9 sample windows fit.
- Tile windows side by side or in a fitting grid, including 2×2 and 3×3 layouts. Saved splits and reserved slots take priority. If a new group exceeds capacity, the current tiles stay in place.
- Tessera verifies that apps fit their tiles and rolls back a group placement it can’t complete. A stationary Ring tap can tile the display when no eligible window is in front, if tap-to-tile is enabled.

## [0.2.0-beta.38] — 2026-12-01

- Splits shows the saved layout and compares what happens when empty space stays between the same layout positions or moves with its neighbouring window.
- Cycles includes an interactive layout example and a direct way to set or edit the shortcut for each cycle.
- Settings previews make Ring zones and spans, display spacing, window labels and feedback timing easier to see. Motion includes still comparisons when Reduce Motion is on.

## [0.2.0-beta.37] — 2026-12-01

- The Ring can select outward layouts at screen edges. Click-to-span uses the same pointer position as the Ring, and Tessera rechecks app exclusions before moving a window.
- Coach actions check that the original windows are still present before applying a layout or restoring a saved split.
- Tessera verifies that cross-display moves land on the requested display, keeps partial moves undoable, and brings unreachable title bars back into view when restoring windows. Matching monitors can keep separate profiles when macOS provides distinct identifiers.
- Reopening a window can reclaim its own slot without disturbing a minimised sibling. Turning off neighbour reflow cancels queued changes, and Forget Split leaves other displays alone.
- Settings opens before Accessibility is granted. Window control still requires the permission. Describe Window handles invalid frame values, and menu shortcut labels disappear when global hotkeys are paused.

## [0.2.0-beta.36] — 2026-11-30

- General, Automation & Data, Shortcuts, Excluded Apps, Updates and About give the full form width to their controls. Layout shortcuts retain an optional example in the shortcut editor.
- Motion now demonstrates Ring selection, window snap speed and preview transitions automatically when you focus or change a control. Feedback shows how long a message stays visible. macOS Reduce Motion keeps these examples still.
- Sidebar selection, hover and keyboard focus use consistent inset corners in both the icon rail and the expanded sidebar.

## [0.2.0-beta.35] — 2026-11-30

- Settings now floats above ordinary windows by default. Turn off “Keep Settings on top” in General to return to normal window ordering.
- Fourteen Settings panes are organised into five groups. A live preview on the right follows the control you edit or open from search. Narrow windows use a preview drawer.
- The Ring uses Ripple + Orbit feedback as you move between layouts. Change it under Motion. macOS Reduce Motion uses a stationary selection marker.
- Window Preview, Feedback, and Automation & Data now have dedicated panes. URL automation is opt-in under Automation & Data.
- Explicit tiling can include covered windows. Window groups retain their saved layout and account for windows that cannot shrink to the requested size.

## [0.2.0-beta.34] — 2026-11-22

- Settings: switching tabs no longer draws the old and new pane on top of each other. The old pane leaves at once and the new one fades in.

## [0.2.0-beta.33] — 2026-11-22

### Auto-tiling fixes

- **Opening apps on an empty display now tiles them.** A new default for *Make room on*, **Any display with two or more apps**: open an app beside one window each of other apps and they are arranged in your learned split, or in equal shares, after a one-second pause. A window alone is never moved. If you had **Displays already tiled** selected, it moves to the new default once; choose it again to keep it.
- **⌘N joins a layout but never starts one**; reopening an app from the Dock counts as opening it.
- **Fewer missed tiles:** slow apps (browsers, Electron apps) are asked again instead of being skipped; a display stuck after a closed window is freed; several races that dropped a new window are fixed.
- **Your actions win:** a Tile, snap, hand move or ⌃⌥Z stops any pending automatic tile on that display.
- **Undo:** a tile the new window refused is put back in the same ⌃⌥Z step.
- **Diagnostics:** automatic-tiling decisions are recorded in macOS Console logs to make troubleshooting easier.

## [0.2.0-beta.32] — 2026-11-14

Settings moves with you: quiet, quick motion that shows where things go, and never gets in the way.

- Clicking a pane in the sidebar fades its settings in with a small rise; the preview's new story fades in beside it. Keyboard switching (⌘1 to ⌘9, arrow keys) stays instant.
- With the sidebar folded to icons, the selection glides from icon to icon, and the icon under the pointer is softly highlighted.
- Clicking the preview replays it: the windows slide back to where they started, then play again. A small replay sign appears when you point at a finished preview.
- Picture choices (light or dark, preview style) and the sidebar icons give a little press when clicked, and their edge firms up under the pointer.
- Search results fade between "no matches" and results; Apple Intelligence picks fade in instead of popping.
- Excluded Apps shows a clear empty state when no apps are excluded.
- With Reduce Motion on, nothing moves or scales: changes fade or happen at once.

## [0.2.0-beta.31] — 2026-11-14

Settings looks the way a Mac app should, and the preview answers the pointer straight away.

- One look, Apple's own: a frosted sidebar running the full height of the window, with the settings and the preview on solid backgrounds, as in System Settings, Finder and Mail. The Window look option is gone.
- Liquid Glass from 0.2.0-beta.30 is withdrawn.
- The Settings window shows only close and minimise; they sit centred over the folded sidebar.
- A stray line across the sidebar is gone.
- Pointing at a setting starts its preview in about a quarter of a second instead of almost a second.

## [0.2.0-beta.30] — 2026-11-14

Settings has a new look, and you choose how it's drawn.

- New: General › App › Window look. Liquid Glass (the default), Frosted or Solid for the whole Settings window: the sidebar, the settings and the preview.
- Liquid Glass and Frosted let your desktop's colours show softly through, with your settings on solid cards. Liquid Glass also floats the sidebar as a pane of glass (macOS 26; Frosted before it).
- Solid draws the window opaque. Reduce Transparency and Increase Contrast always draw it plain and opaque.
- The preview beside each pane no longer shows a picture behind it.

## [0.2.0-beta.29] — 2026-11-13

Settings respond to the mouse again.

- Sliders, switches, pop-up menus and buttons in Ring, Shortcuts, Cycles, Displays, Splits, Motion and Appearance ignored clicks and drags since 0.2.0-beta.26. The picture behind the preview on the right was catching them. It no longer does.
- Picker changes in Settings now always apply on the main thread.
- Tessera's windows come to the front the supported way on current macOS.

## [0.2.0-beta.28] — 2026-11-13

Tessera no longer shuffles your windows when an app shows a small alert or progress window.

- Windows that can't be resized, such as Finder's "can't be completed" alerts and About boxes, are never pulled into a split. A run of alerts beside a split no longer makes the windows next to them shrink and grow back each time.
- Short-lived windows that can't zoom, such as Finder's Copy progress window, no longer join a split as they appear and close.
- Tile All Windows leaves windows that can't be resized where they are.

## [0.2.0-beta.27] — 2026-11-13

Tessera now uses less memory and does less work while you use it.

- Closing Settings or the welcome window now frees the memory it used. Settings opens on the same page with your search and window position kept. Text half-typed in a filter or a new theme name is cleared.
- Tips free their memory once they fade out.
- The Ring does less work as you move the mouse.
- A smaller app download and a smaller command-line tool.

## [0.2.0-beta.26] — 2026-11-13

- Settings has a live stage beside the panes. It acts out what you point at, and you can drag the ring to resize it, drag column edges and split seams, and pick preview fills from pictures. On narrow screens the stage folds behind a Preview button.
- Splits now recover across displays, Spaces and new windows. A fixed-size window no longer leaves a hole, and a window that landed off its slot is never resized while others settle.
- Undo now undoes the latest command you started, including a move still under way, and ends any split recovery in progress.
- Window moves report honestly when they fail, and placements are checked after each move.
- Shortcut recorders no longer clash, and there is a display picker.
- Reliability: settings load tolerates damaged files, settings save on quit, and the keyboard tap and window watchers recover on their own.
- VoiceOver, confirmations and wording polished throughout.

## [0.2.0-beta.25] — 2026-11-12

- Splits are now learned only from changes you make with the mouse. An app resizing its own window (such as Finder), or macOS moving windows after sleep or a Space switch, no longer saves a split. That could leave a big empty space in the middle that Tile and closing windows kept putting back.
- Tile now says "Already in your split" when the windows are already in their split, instead of "Tiled" with nothing moving.

## [0.2.0-beta.24] — 2026-11-11

### Splits, hotkeys and the shortcut card

- **A quit app comes back to its split when you reopen it.** If you quit an app that sat beside other windows, the window left behind grows to fill the space. Reopening the app now puts it back beside that window, in your remembered split when there is one. Before, with Settings › Splits › Make room on set to "Displays already tiled", the reopened app opened on top of the window instead.
- **The menu no longer shows hotkeys while they're switched off.** With Settings › Shortcuts › Use global hotkeys off, the menu still listed each item's hotkey, so they seemed to work only while the menu was open. Turn the switch on and hotkeys work in every app.
- **The shortcut confirmation shows its full text.** Messages such as "Tiled 3 windows · your split" were cut off at the end.

## [0.2.0-beta.23] — 2026-11-11

### Splits: new windows tile in more reliably, with an optional wait

- **Apps that take a while to open now tile into their remembered split.** Messaging, dictation and browser apps can take several seconds to show their first window after launch. Tessera used to stop looking before the window appeared, so it opened floating on top of your tiled windows. It now keeps looking for up to 12 seconds.
- **New setting: Settings › Splits › Wait before tiling a new app.** Enter a number of seconds (0–60). A window from apps you haven't arranged together before is tiled in equal shares only if it's still open when the wait ends, so an app you open for a moment (such as Finder or quick utility apps) is left alone. Apps you've arranged together before get their remembered split straight away. 0 (the default) tiles right away. Search Settings for "wait" or "delay" to find it.

## [0.2.0-beta.22] — 2026-11-10

### Splits: closing a window fills its space more reliably

- **Closing a window now fills its space even when the window came back late or in its old spot.** Apps such as floating utility or dictation apps reopen exactly where Tessera last tiled them, or show their window a moment after you switch to them. Tessera used to miss those windows, so closing one left an empty column. It now picks them up and re-tiles the rest into your remembered split.
- **New setting: Settings › Splits › When a window closes but its app keeps running.** Choose *Re-tile remaining windows* (the default) or *Leave the space empty* for apps that stay in the Dock after you click the close button. Search Settings for "close button" or "dock" to find it.

## [0.2.0-beta.21] — 2026-11-10

### Menu bar: Columns submenu fits the display you're on

- **The Columns submenu lists only the counts your front window's display allows**, instead of a fixed 2–8 on every screen that quietly clamped.
- **The current count is ticked**, so you can see how many columns the display uses.
- **One More / One Fewer Column grey out at the ends of the range**, so they never do nothing.
- While Tessera finds the front window, the submenu briefly shows "Finding Front Window…"; with no window in front it says "No Window in Front".

## [0.2.0-beta.20] — 2026-11-10

### Settings search: results drop down, flip switches in place

- **Search sits in the middle of the title bar** ("Search Tessera", **⌘F**). Results now drop down under it instead of replacing the sidebar, which stays where it is.
- Results are grouped by pane under its icon, with the words you typed in bold and where each setting lives.
- **On/off settings have their own switch in the results.** Click it, or press **⌥↩**, to change the setting without leaving the search.
- **↑ ↓** move, **↩** opens the setting's pane with the row highlighted, **esc** clears. Click back into the field to see the results again.
- The sidebar ends with Tessera's icon, name and version; click it for About.

## [0.2.0-beta.19] — 2026-11-10

### Settings sidebar: fits its names, resizes, blends in

- The sidebar now shares the window's background, so it no longer looks like a separate grey panel.
- It is narrower, sized to fit the longest pane name in full at your Mac's sidebar text size.
- **Drag its edge** to make it wider, or narrower down to that fitted width. Keep dragging and it switches to icons only; drag back out to see names again. Your width is remembered.
- The search field shows its **⌘F** shortcut until you start typing.
- Search results wrap onto more lines instead of being cut off.

## [0.2.0-beta.18] — 2026-11-10

### Settings sidebar: docked icons, a smooth switch, search in the title bar

- **Icons only** is now a slim column docked to the window's edge, with the groups close together.
- Switching between names and icons (**⌃⌘S**) now glides instead of snapping.
- **Search** sits at the right end of the title bar, one click away in either mode (**⌘F** still works). Typing while only icons show opens the matching settings; clearing the search returns to icons.
- The title bar is slimmer, and pane icons no longer have a white outline.
- The sidebar's edge can no longer be dragged; use the sidebar button to switch.

## [0.2.0-beta.17] — 2026-11-09

### Settings sidebar: names or icons

- A sidebar button now sits beside the **Tessera Settings** title (**⌃⌘S**). It switches the sidebar between pane names and icons only; hover an icon to see its name. Tessera remembers your choice.
- The sidebar can no longer disappear. Dragging its edge closed now leaves the icons showing.
- With icons only, the magnifying glass at the top (or **⌘F**) widens the sidebar for searching.

## [0.2.0-beta.16] — 2026-11-09

### Splits, organised by display

- **Settings › Splits** now shows one row per display: its name, how many splits Tessera has learned there, and **Manage…**. Stays tidy with one monitor or many; disconnected displays are marked "Not connected".
- **Manage…** opens that display's splits in a sheet: app icons and names, when each was learned, and search by app.
- Forget one split with its ⊖ button, select several and press Delete, or forget everything on that display. Forgetting several asks first.

### Ring picker glides

- In **Ring › Directions**, a soft highlight now glides around the ring as you hover between layouts, taking the short way round, and the layout under it lifts slightly.
- The keyboard focus (← →) glides the same way.
- With Reduce Motion on, the highlight moves without animating.

## [0.2.0-beta.15] — 2026-11-09

### Settings, reorganised

Settings is now grouped by what you're doing:

- **General**
- **Controls:** Ring, Shortcuts, Cycles, Excluded Apps
- **Windows:** Displays, Splits
- **Look:** Appearance (formerly Overlay), Motion
- **Updates** and **About**

⌘1–9 follow the new order; ⌘0 opens About.

- The keys that open the ring now live at the top of **Ring**. Ring covers how the ring behaves; how it looks (show the ring, icons, grid lines) is in **Appearance**.
- Ring colours have one home: **Appearance › Ring colours**.
- Much less text. Short lines under each pane title, and an ⓘ beside a section when you want the details. Warnings still show where they matter.
- **About:** a copy icon beside the version replaces the Copy version button.
- Settings search finds every setting in its new place.

## [0.2.0-beta.14] — 2026-11-09

### Settings sidebar fits the search field

The Settings sidebar opened too narrow, so the search field cut off the first letter of "Search settings". The sidebar now opens at a comfortable width and never gets narrow enough to clip the field.

## [0.2.0-beta.13] — 2026-11-09

### Search your settings

A search field at the top of the Settings sidebar finds any setting from a rough description, such as "remove gap between tiled apps". Pick a result, or use ↑ ↓ and Return, and Settings opens the pane, scrolls to the setting and highlights it.

- ⌘F focuses the field. Esc or the clear button brings the pane list back.
- Typos, half-typed words and everyday words (spacing, gap, gutter) all work.
- On Macs with Apple Intelligence turned on, a search written as a sentence is also read by Apple's on-device model. Nothing leaves your Mac. General › App › **Understand searches with Apple Intelligence** turns this off.

### Updates have their own pane

Settings › **Updates** holds every update control: Last checked, Check Now, how often to check, automatic install and beta versions. It has its own Restore Defaults.

- If Tessera was replaced while it was open, a check now says to quit and reopen Tessera, instead of failing with "Update Error!".

### Menu bar icons

- The icon you pick now always shows. While hotkeys are paused, a small pause disc sits in its corner instead of replacing it.
- Eight new icons drawn in the app icon's tile style: Tiles, Badge, Slot, Mosaic, Ring, Split, Columns and Quarters. Your saved choice carries over to the nearest new icon.

## [0.2.0-beta.12] — 2026-11-08

### Opening a window makes room

When an app opens a window beside windows that are already tiled side by side, Tessera tiles them again with the new window. If you've taught a split for those apps, they go back to it. Otherwise each window gets an equal share. Adjust them by hand, and Tessera remembers that split for those apps next time.

- A "Made room for …" card explains what happened. ⌃⌥Z undoes it.
- Settings › Splits › **Make room when a window opens** turns this on or off. It's on by default.
- **Make room on** has two options:
  - **Displays already tiled** is the default.
  - **Also wherever the apps have a split** also arranges a display when you open an app you've taught a split for.
- Unhiding an app or switching Spaces never rearranges your windows.
- A window opened inside an app that's already in front (⌘N) isn't tiled in yet.

## [0.2.0-beta.11] — 2026-11-08

### Fixed
- The Settings title bar is now the same height on every pane. Switching away from Excluded Apps no longer leaves the sidebar partly hidden under the title bar.
- The Excluded Apps filter now sits at the top of the app list and appears once at least one app is excluded.

## [0.2.0-beta.10] — 2026-11-08

### Fixed
- Grid layouts with a very large gap no longer place windows outside the usable area of the display.

### Other
- Tessera is now licensed under GPL-3.0, with privacy and security notices included.
- README updated with screenshots and a short release procedure.

## [0.2.0-beta.9] — 2026-11-07

- Changed: the ring always shows its wedge icons. Ring › Appearance › Layout icons offers Layout pictures or Arrows; "None" is gone, because it left the ring (and the Ring pane's wedge picker) blank. If you had chosen None, you'll see layout pictures again.
- Changed: About's icon in Settings is pink, so it no longer looks like General's.

## [0.2.0-beta.8] — 2026-11-07

- Fixed: windows that sit with a gap between them (for example after macOS restores them at login) now close it the first time you drag an edge. Before, "Resize neighbours to fill the display" did nothing across a gap, and Tessera saved the gap as part of your split.
- Splits already saved with a gap stay until your next adjustment, or until you forget them in Settings › Splits.

## [0.2.0-beta.7] — 2026-11-07

- New: the menu bar menu shows each item's hotkey at the right edge, such as ⌃⌥T for Tile All Windows and ⌃⌥Z for Undo Last Move, so you can learn them from the menu. A hotkey you change shows the next time the menu opens.
- New: Settings › General › Menu bar › Show each item's shortcut (on by default) hides them.

## [0.2.0-beta.6] — 2026-11-07

- New: closing a window no longer leaves a gap. When a window that sits side by side with others closes (or its app quits), the rest cover its space straight away: the apps left go back to the split you taught Tessera for them, or, without one, the window beside the space you used last grows into it. A column beside a closed column widens together. ⌃⌥Z puts the windows back.
- New: Settings › Splits › Fill the space when a window closes (on by default) turns it off.
- New: setup has a "Tiling that remembers" step, and a tip explains the first gap Tessera fills.

## [0.2.0-beta.5] — 2026-11-07

- New: What Just Happened? Press ⌃⌥/ (or choose What Just Happened? in the menu bar) and a card explains Tessera's last move: which windows it tiled, whether it used your learned split, and what to press to change it. ‹ and › step through the last 10 events. From the command line: `tessera explain`.
- New: tips that appear on their own. The first time you tile, and when Tessera does something you might not expect (such as tiling with a split you taught it), a card points at the windows and explains what happened. The first Tile card can walk you through dragging an edge: the neighbours follow, Tessera saves the split, and Undo puts the old split back.
- New: buttons on the card for Tile Evenly Instead, Forget This Split and Undo.
- Turn tips off, or stop the screen dimming behind them, in Settings › General › Help.

## [0.2.0-beta.4] — 2026-11-05

- Fixed: neighbours now fill the space without a Tile first. Snap windows side by side any way you like (Ring, shortcuts, menu) and resizing one makes the windows beside it follow, from launch onwards. It keeps working after Undo, a display change, sleep and wake, and Tile Evenly. Tile Evenly still never overwrites your learned split.

## [0.2.0-beta.3] — 2026-11-04

- New: neighbours fill the space. After a Tile, resize or move one window and the windows beside it follow its new edges, so no part of the display is left empty. The new arrangement is remembered as your split. Turn it off in Settings › Splits › "Resize neighbours to fill the display".
- Fixed: one ⌃⌥Z after a Tile now undoes only the Tile's own moves, and every window undoes in the order it moved, even if you moved a window with a shortcut while the Tile was still gliding.

## [0.2.0-beta.2] — 2026-10-29

- New: Tile Evenly. Tiles every window on a display in equal shares, ignoring your learned split without forgetting it. Find it in the menu bar under Snap, in Shortcuts, App Intents, AppleScript, `tessera tile evenly` and `tessera://tile/evenly`.

## [0.2.0-beta.1] — 2026-10-05

### Tessera 0.2.0 beta 1

The first beta delivered through Tessera's built-in updater.

**New**

- **Check for Updates.** It's in About, the menu bar menu and General › Updates. Tessera checks on the schedule you choose (daily, weekly, fortnightly or monthly), shows these notes, and installs only updates signed with Tessera's key. Turn on "Include beta versions" to receive betas like this one.
- **Update cue.** When an automatic check finds an update, a dot appears on the menu bar icon and the menu item reads "Update Available…".
- **Learned splits.** After Tile or Remember Split, Tessera learns how you adjust a display's windows and reuses those sizes next time. Manage them in Settings › Splits.
- **Icon-only Ring**, with an action caption and shortcut receipts.

**Changed**

- About has its own pane (⌘0).

This beta isn't notarised. On a Mac that hasn't run Tessera before, Control-click the app and choose Open the first time.
