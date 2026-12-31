# Tessera User Guide

Tessera snaps windows into a grid that fits each display. A 14" MacBook gets halves and quarters. A 49" ultrawide starts with five columns. You hold a key chord, move the mouse, and let go.

This guide covers every feature, with examples. Jump to the part you need:

1. [Getting started](#1-getting-started)
2. [The ring: flick and point](#2-the-ring-flick-and-point)
3. [Columns and displays](#3-columns-and-displays)
4. [Hotkeys](#4-hotkeys)
5. [Cycles](#5-cycles)
6. [Tiling every window](#6-tiling-every-window)
7. [Learned splits](#7-learned-splits)
   - [7a. Named layouts](#7a-named-layouts)
   - [7b. Restore My Desk](#7b-restore-my-desk)
8. [Undo and Redo](#8-undo-and-redo)
   - [8a. What Just Happened?](#8a-what-just-happened)
9. [The menu bar menu](#9-the-menu-bar-menu)
10. [Settings, pane by pane](#10-settings-pane-by-pane)
11. [Automation: command line, URLs, AppleScript, Shortcuts](#11-automation)
12. [Troubleshooting](#12-troubleshooting)

---

## 1. Getting started

**Requirements:** macOS 15 Sequoia or later.

### First launch

A short setup window walks you through five steps:

| Step | What it does |
|---|---|
| Snap windows with the ring | An animation of the gesture. |
| Allow Accessibility | **Required.** Tessera moves and resizes other apps’ windows through macOS Accessibility. You can open Settings and edit preferences before granting access. Choose **Grant…** and turn Tessera on in System Settings. |
| Move your first window | Hold the trigger and flick a real window. Setup tells you where it went, and **Undo it** puts back that exact move. If the window was already there, setup says so; try another direction. You can continue without trying it. |
| Should Tessera tidy up for you? | **Only when I ask**: windows stay put until you move them. **Automatically**: when you open an app, the others make room for it, and they fill the space when one closes. |
| You’re ready | Your three main shortcuts, where Tessera lives, and **Open Tessera when I log in**. |

On a new Mac, **Only when I ask** is already chosen, so nothing rearranges by itself until you choose otherwise, even if you close setup early. If you already use Tessera, updating changes nothing. Setup shows how it behaves now and changes it only if you pick the other choice. If your own mix in **Settings › Splits** matches neither, setup says so and leaves it alone.

You can close setup at any point. **Finish Setup…** stays in the menu bar menu and brings you back to the page you left, until you choose **Start using Tessera**. If you set Tessera up before this was added, you won’t see it.

With **Only when I ask**, Tessera doesn't [make room for new windows](#opening-a-window-makes-room) or [fill a closed window's space](#closing-a-tiled-window). Turn either on later in **Settings › Splits**.

> **Accessibility still shows "Not granted"?** An older Tessera build may have left a stale entry. Choose **Fix Permission** on that step to reset it, then grant again.

### Your first snap

1. Click a window in another app, such as Safari.
2. Hold the trigger: **Left Control + Left Option + Left Command** (⌃⌥⌘) by default.
3. Move the mouse a little to the right.
4. Let go. The window fills the right half of the screen.

Press **⌃⌥Z** to put it back. The Tessera icon in the menu bar has the [rest of the commands](#9-the-menu-bar-menu) and opens Settings.

> **Want window thumbnails in the preview?** Choose **Window snapshot** in **Settings › Window Preview**. Tessera asks for the optional Screen Recording permission only when you choose that style.

---

## 2. The ring: flick and point

Hold the trigger to open the ring around the cursor. Flick for a direction or slow down to point at a column.

### Flick: a quick move picks a layout

The ring has eight wedges. Flick quickly and straight towards one, then release. A long flick still uses that direction.

| Direction | Default layout |
|---|---|
| Up | Maximise |
| Up-right | Top-right quarter |
| Right | Right half |
| Down-right | Bottom-right quarter |
| Down | Centre |
| Down-left | Bottom-left quarter |
| Left | Left half |
| Up-left | Top-left quarter |

You can change what each direction does in **Settings › Ring › Directions**. The available layouts are: Maximise, Centre, the four halves and the four quarters.

### Point: slow down to pick a column

Move past the **point threshold** (90 pt by default), then slow down or pause. The display’s grid shows the column under the cursor, even at the screen edge. Move back towards the icons to pick a direction again.

- **Height bands:** with the cursor near the top of the screen (the top 30%), the window takes the top half of the column. Near the bottom 30%, it takes the bottom half. Anywhere in between, it takes the full height.
- **Span several columns:** move past the point threshold, click the first column, then move to another column. The window spans every column between the two.
- **Change the column count:** scroll while holding the trigger. The grid uses the pending count. Release the trigger to save it for that display.

**Example: a 49" ultrawide with 5 columns.** Hold the trigger, move far left until column 1 lights up, click, then move to column 2. Let go. The window fills the two left-most columns, about 40% of the screen.

![The Settings example for Click while pointing to span several columns: four numbered columns with columns 2 and 3 highlighted, labelled Columns 2–3](images/column-span.png)

### Cancelling

Press **Esc** or right-click to leave the window and saved column counts as they were. Return to the ring’s empty middle and release the trigger to leave the window in place and save any pending column changes.

### The preview

While you hold the trigger, Tessera shows where the window will land:
- a box in the target position (a tinted box, a snapshot of the window, or the app's icon; see [Appearance](#appearance))
- a label with the exact size and slot, for example "1280 × 1047 · cols 2–3 · top"
- dimming over the windows it will cover
- a dashed outline of where the window is now
- a thin outline of where each neighbour that makes room will go

![The Settings example for Outline where neighbours will move: the destination labelled 744 × 933, Right half, a dashed outline of the window where it is now, and a thin line around the left half](images/preview-outlines.png)

Tessera shows a neighbour's new place only when it has good reason to. You won't see one when a window doesn't answer, is still moving or has refused that size before, or when you have just changed the columns with the Ring. If a window opens, closes or moves while the Ring is open, the outlines clear and come back once things are still. If it's the window you're about to move, they stay away until it's back where it was.

macOS doesn't say how small an app can go. A window that would shrink below 640 points wide or 400 points high isn't outlined until it has been that small once. If an app won't go as small as an outline shows, that outline can be wrong the first time. Tessera then remembers the size until the app quits. Neighbours make room when **Splits › Rebalance neighbours after snapping** is on.

Both outlines are on unless you have switched them off. In **Window Preview › Around the preview** they are **Outline where the window is now (dashed)** and **Outline where neighbours will move**. They also belong to your theme, so choosing another theme uses that theme's choice.

### Tap to tile (off by default)

In **Settings › Ring › Gestures**, turn on **Press and release without moving to tile all windows**. Pressing and releasing the trigger without moving the mouse then runs [Tile All Windows](#6-tiling-every-window) on that display. Pointing still selects a slot for the front window.

### Drag to snap (off by default)

You can also place a window by dragging it. In **Settings › Ring › Drag to snap**, turn on **Snap windows dragged to a screen edge**. Then drag any window by its title bar until the pointer reaches an edge:

| Where | The window gets |
|---|---|
| Left or right edge | That half of the display |
| A corner | That quarter |
| Top edge | The whole display |

The preview shows the destination before you let go. It has no dashed outline, because the window is under the pointer. Move away from the edge and the window stays wherever you drop it. **Esc** cancels Tessera’s part, but macOS can still tile the window at an edge it handles (see below). Each place has its own switch: **Left and right edges**, **Corners** and **Top edge**.

![The Settings example for Snap windows dragged to a screen edge: the pointer at the left edge and the left half filled and labelled 744 × 933, Left half](images/drag-to-snap.png)

Where two displays meet, the pointer can pass straight through, so it has to rest at the edge first. **Pause at shared edges** sets for how long (0.5 seconds unless you change it).

A dragged window follows the same rules as one you place with the Ring: gaps, padding, excluded apps, minimum sizes and making room for neighbours. **⌃⌥Z** puts it back where it was before you picked it up.

**If macOS already does this.** macOS 15 and later can tile a window you drag to an edge. Tessera never changes that setting, and stays out of the way at the edges macOS uses. macOS may tile a window there whatever Tessera is set to, and **Esc** cancels only Tessera's part. To use Tessera at those edges, open **System Settings › Desktop & Dock › Windows** and turn off **Drag windows to left or right edge of screen to tile** (it covers the corners too) and **Drag windows to menu bar to fill screen**. If **Hold ⌥ key while dragging windows to tile** is on, Tessera also does nothing while you hold ⌥.

### Driving the ring with the keyboard

While the trigger is held, these keys control the ring:

| Key | Action |
|---|---|
| ← / → | Move one column |
| ⇧← / ⇧→ | Extend the span |
| ↑ / ↓ | Switch between the bottom, full and top bands |
| 1–9 | Jump to that column |
| = / −, or keypad + / − | One more or one fewer column |
| Tab / ⇧Tab | Next or previous display |
| Return | Apply and close |
| Esc | Cancel |

On a portrait display, ↑ / ↓ move between rows and ⇧↑ / ⇧↓ extend the span.

**Settings › Ring › Ring keyboard** shows the column keys for your keyboard layout and lets you turn off Ring navigation.

---

## 3. Columns and displays

Each display gets its own grid, sized from its usable width. Tessera aims for columns about **768 pt** wide, and keeps them between 640 pt and 1280 pt where the display's size allows. There are at most 8 columns. You can change these under **Settings › Displays › Automatic column sizing**.

| Display | Usable width | Columns allowed | Default |
|---|---|---|---|
| 14" MacBook Pro | ~1512 pt | 2 | 2 |
| 49" 32:9 ultrawide (3840 × 1080) | 3840 pt | 3 to 6 | 5 |

A portrait display uses **rows** instead of columns, stacked top to bottom.

**Changing the count** (Tessera remembers it for displays it can identify across reconnects):
- scroll while holding the trigger, then apply the Ring
- **⌃⌥=** / **⌃⌥−**
- the menu bar's **Columns** submenu (**Rows** when every display is portrait, or the front window is on one)
- **Settings › Displays**

**Gap and padding:** the gap is the space between windows. Padding is the space at the screen edges. Both are 8 pt by default and can be set per display in **Settings › Displays**.

### When one window remains

In **Settings › Displays**, set **When one window remains** separately for each screen. Leave the laptop on **Fill display** and choose **Centred third** on an ultrawide. Other choices keep the window in place or centre it at half or two-thirds width. For a custom frame, arrange the only window, then choose **Last Window › Use This Layout for This Display** in the menu bar.

Open **Last-window preferences** on that display to choose what Tessera learns.

- **Learn manual moves and resizes** remembers the only window after you finish dragging it by its title bar or edge. The saved size and position belong to that app on that display. Automatic placements, Undo and snaps do not teach a new size.
- **Apply when opening alone** uses the same preference when an app opens alone or Tessera starts. It needs **Make room when a window opens** in Splits.
- A saved app preference takes priority over the display default. Turning off learning keeps previous choices. Use **Forget** beside the app to return to the display default. Single-window preferences do not take up space in the learned splits list.

Both options start off. Automatic placement and learning require **Learn from my adjustments** in Splits. Closing a neighbour also requires **Fill the space when a window closes**. A reserved space stays empty when **Leave the space empty** is selected.

When just one eligible window is present, **Snap Front Window › Last Window** in the menu bar lets you centre it at one third, remember the current frame for the app, or keep the app in place. **Remember Split** and **Forget This Split** update the same per-app preference when only one window is on the display, and **Tile All Windows** reuses that preference (or the display’s last-window layout) instead of expanding over it; use **Tile Evenly** to fill the display without changing what you saved. After an automatic expansion, choose **Undo Automatic Expansion** or use **Undo Last Move** (⌃⌥Z by default) before making another move.

**Moving to another display:** **⌃⌥N** (next) and **⌃⌥P** (previous). The window keeps its relative column position on the new display. If it wasn't in a column, it is scaled to the same proportion of the screen.

---

## 4. Hotkeys

These work without the ring. You can rebind every one of them in **Settings › Shortcuts**.

| Hotkey | Action |
|---|---|
| ⌃⌥← | Cycle "left": left half → first column → first two columns |
| ⌃⌥→ | Cycle "right": right half → last column → last two columns |
| ⌃⌥↑ | Maximise |
| ⌃⌥↓ | Centre |
| ⌃⌥1 … ⌃⌥9 | Column 1 … 9 |
| ⌃⌥= / ⌃⌥− | One more / one fewer column |
| ⌃⌥N / ⌃⌥P | Move to the next / previous display |
| ⌃⌥T | Tile All Windows |
| ⌃⌥Z | Undo the last move |
| ⌃⌥⇧Z | Redo the last move you undid |
| ⌃⌥/ | What Just Happened? (see [8a](#8a-what-just-happened)) |
| ⌃⌥⌘, | Open Settings |

**Adding a shortcut:** in **Settings › Shortcuts**, choose **Add Shortcut**. The new recorder stays under the button until you add another shortcut or leave the pane. Pick a command (Move Window, Run Cycle, Change Columns, Move to Display, Tile All Windows, Tile Evenly, Remember Split, Forget This Split, What Just Happened?, Undo Last Move, Redo Last Move or Open Settings), then record the keys.

**Recording keys:** click the shortcut (or select it and press Space), then type the new one. Esc cancels; Delete clears.

**Conflict warnings:** if a shortcut matches a macOS shortcut, Tessera shows a warning. The shortcut still works.

**Turning them all off:** **Enable global shortcuts** switches every shortcut off at once. Each one keeps its own setting for when you turn them back on. The ring still works.

![Settings › Shortcuts: the Enable global shortcuts switch, Add Shortcut, and default shortcuts for Maximise, Centre, Undo Last Move, Redo Last Move, Tile All Windows and Columns 1 to 4](images/settings-shortcuts.png)

---

## 5. Cycles

A cycle is a list of positions that one hotkey steps through. Press it again within **2 seconds** on the same window to move to the next step. After the last step, it wraps back to the first. A step that wouldn't move the window is skipped.

**Example:** with the default "left" cycle, press ⌃⌥← three times:
1. Left half
2. First column
3. First two columns

Edit cycles in **Settings › Cycles**. Each step is either an **Action** (such as Left half) or a **Columns** range with a band (full, top or bottom). A cycle can also be pinned to a display. Reorder steps with the arrows, or select a step's number and press ⌘↑ / ⌘↓.

> Renaming a cycle updates the shortcuts that run it. Deleting a cycle leaves its shortcuts disabled.

![Settings › Cycles: the three steps of the “left” cycle, Left half, column 1 and columns 1 to 2, with a Next Layout button in Live Preview](images/settings-cycles.png)

---

## 6. Tiling every window

Tile All Windows is in the menu bar menu. Open **Snap Front Window** there for the other two.

| Command | What it does |
|---|---|
| **Tile All Windows** (⌃⌥T) | Uses your [learned split](#7-learned-splits) for those apps when there is one. Otherwise it chooses a layout that fits the display. |
| **Tile Evenly** | Uses equal-sized tiles. Your learned split is kept for the next Tile All Windows, and changes you make afterwards are not learned. |
| **Remember Split** | Saves the current arrangement of visible windows. |

Choose **Group tiling layout** for each display in **Settings › Displays**. It applies to both Tile commands and to [making room for a new window](#opening-a-window-makes-room).

- **Automatic** tries one line first, then a grid when the group needs more room.
- **Side by side** keeps one horizontal line on a landscape display. On a portrait display this option is **Top to bottom** and keeps one vertical line.
- **Prefer a grid** tries a grid first for three or more windows, then a line. Two windows use halves in the display’s usual direction when they fit.

If neither the usual line nor a grid fits, **Automatic** and **Prefer a grid** can try a line in the other direction.

When three windows use a landscape grid, **Tile All Windows** puts one in a full-height half and two in the quarters beside it. **Tile Evenly** gives all three equal tiles, leaving one quarter empty in a 2 × 2 grid. Larger groups can use more rows or columns when there is room. Tessera places the windows near their current positions.

Tessera calculates how many windows fit using the available space after gap and padding and the display’s group limits. If there are too many windows, the command reports the capacity and leaves the current arrangement in place.

- **Display.** The Tile commands use the front window’s display, or the display under the cursor if no window is in front.
- **Windows.** Both commands include resizable windows in the current Space, even when another window covers them completely. Turn off **Include covered windows when tiling** in **Settings › Splits** to use only windows with an exposed area. Apps on your [Excluded Apps](#excluded-apps) list stay where they are.
- **Order.** A line follows the windows’ current order along that line. A saved split can restore its own positions.
- **Undo.** One ⌃⌥Z puts every tiled window back.

**Example.** Dia, Claude and Codex are open on the ultrawide with **Automatic** selected.
- First **Tile All Windows** → three equal thirds. The message reads "Tiled 3 windows".
- Drag Dia's edge so it takes half the screen → Claude and Codex shrink to fill the rest. A second later, Tessera remembers this split.
- Next **Tile All Windows** with those three apps → Dia gets half again. The message reads "Tiled 3 windows · your split".
- Open ChatGPT as well → four apps are a different set, so the next tile gives four equal columns on the ultrawide.
- With the original three apps, **Tile Evenly** gives equal thirds again and keeps the half-screen split saved.

---

## 7. Learned splits

Tessera learns how you like windows arranged, separately for each set of apps on each display.

![Settings › Splits: the Automatic tiling, Swapping windows, and Closing and opening windows switches, with an example of one window filling the gap another left](images/settings-splits.png)

This example has both automatic switches on. On a new install they are off unless you chose **Automatically** in setup.

### Neighbours follow your edits

When two or more windows sit side by side on a display, Tessera watches them. Drag one window's edge and its neighbours move to fill the space, keeping the configured gap. Nothing is left uncovered and nothing overlaps. This works from launch; you don't need to tile first. If a neighbour is already as small as its app allows, the divider comes back to where they both fit. It needs both **Learn from my adjustments** and **Resize neighbours to fill the display** on (both are on by default).

### Swapping two windows

Drag a tiled window by its title bar, drop it on another window in the same tiled group, and the two trade places. While the pointer is over the other window, Tessera shows where each one will go, with a label such as "Swap with Notes". Drop it anywhere else, or press **Esc** first, and nothing else moves.

![The Settings example for swapping: window A dropped on window B, then the two in each other's places](images/swap-windows.png)

- Each window takes the other's place and size. If an app won't take the size, the tiles close up around it. If that can't work, Tessera puts the windows back where it can. A message says why, and names any window that isn't back or that it couldn't check. If you change Space or a display changes partway, it moves nothing further.
- The new order becomes the group's saved split, as when you adjust it by hand. It isn't saved after Tile Evenly, or with **Learn from my adjustments** off.
- One **⌃⌥Z** puts both back where they were before the drag, and gives the saved split back.
- A window that sits over the other one (a picture in picture, say) stops it being lit, and if one comes over it before you let go, nothing swaps.
- **Esc**, the Ring opening, a locked screen or sleep each cancel the drag, even a moment before you let go.
- Swapping also works on windows you lined up yourself, as long as they fill the display. Windows that only sit apart from each other don't swap.

Turn it off in **Settings › Splits › Swapping windows**.

### Closing a tiled window

When you close or quit a tiled window and **Fill the space when a window closes** is on, Tessera checks the saved sizes for the windows that remain. It's off on a new install unless you chose **Automatically** in setup.

- **A stacked window grows first.** When one of two windows stacked in a column closes, the other takes the whole column. Choose **Restore the saved split** under **When a corner window closes** to use your split instead.
- **Then your split.** If you've saved a split for the remaining apps on that display, they go back to it. After a layout that filled the display, a split that would leave part of it empty is skipped.
- **Then remembered sizes.** For a row or column without a matching split, Tessera gives the freed space to the apps with the strongest record of direct resizes or distinctive saved sizes. It uses the remaining space for the next app with a remembered size.
- **A nearby window can fill the gap.** Without useful size history, the recently used window beside the empty space stretches into it. A column beside a closed column can widen together. If overlapping windows prevent this, Tessera fits the remaining tiled windows back into the available space, accounting for each app’s minimum size.

If another window is in the way when a tile closes, Tessera leaves it alone. For a layout that filled the display and has no reserved spaces, Tessera waits up to 40 seconds for the obstruction to clear. It checks the remaining windows again before it fills the space. Moving a tile by hand, choosing another layout or undoing a move on that display cancels the wait.

If a gap remains, press **⌃⌥/** for **What Just Happened?**. You can also choose **Snap Front Window › Tile Evenly** from the menu bar to give the windows equal sizes and keep your saved split. Automatic filling can give more space to one neighbour, so three windows on a wide display won’t always get equal thirds.

Press **⌃⌥Z** to put the windows back. It needs **Learn from my adjustments** and **Fill the space when a window closes** on. The second is off on a new install unless you chose **Automatically** in setup.

Minimising a window uses the same sizing rules. When you restore it, it fits back in the way a newly opened window does. To keep its space empty instead, choose **Leave the space empty** under **When a window is minimised**: nothing moves, and the window comes back to where it was. Hiding an app (⌘H) doesn't count as closing.

### Opening a window makes room

**Make room when a window opens** is also off on a new install unless you chose **Automatically** in setup. If there is a saved split for the apps now on the display, Tessera uses it. Otherwise it uses the display’s group layout, the same as Tile All Windows. When a returning app or window has a reserved space, the other windows can share a row or column beside it. If the new group won’t fit, Tessera leaves the existing layout in place.

Tessera waits until you let go of the mouse button before it adds a window to a layout or fills an empty space.

A card explains what moved. Press **⌃⌥Z** to put the windows back. **Make room on** controls when an app can start a layout on a display that has no tiled group.

- **Every display** starts a layout when you open an app (or reopen it from the Dock) beside one window each of other apps. This is the default. The group must fit the display’s chosen layout and limits, or have a saved split.
- **Also wherever the apps have a split** starts a layout on an untiled display when the apps there have a saved split.
- **Displays already tiled** makes room only on a display with a tiled group.

A lone window on a display stays where it is. An app you reopen can return to its saved slot when another member of its split is still there. A new window in an app you’re already using (⌘N) can join an existing layout.

### How a split is learned

About **1 second** after you stop adjusting, Tessera saves the arrangement as a **split**. Only changes you make with the mouse (dragging or resizing a window) are saved; an app resizing its own window, or macOS moving windows after sleep or a Space switch, never is. A split is keyed by:
- **the display**, and
- **the set of apps** on it. App order doesn't matter. Two Chrome windows count as two.

The next **Tile All Windows** with the same apps on the same display reuses it. A settled drag that directly resizes a window counts towards that app’s priority. Tessera keeps up to 50 splits. To make room for another, it drops the one used longest ago. A split you saved with **Remember Split** is never dropped; only you can forget it.

A split can be narrower than the display’s **Minimum tile width**: you chose its sizes. Its spaces also follow later changes to the display’s gap. Splits saved by an older version of Tessera keep their original gap until you save or adjust them again.

### Settings › Splits

| Setting | Default | Meaning |
|---|---|---|
| Include covered windows when tiling | On | Tile All Windows and Tile Evenly include windows fully covered by other windows on the same display and Space. With this off, they use windows with an exposed area. |
| Learn from my adjustments | On | Off: Tessera stops watching windows, so it learns nothing new and neighbours no longer follow your edits. Splits you already saved (or save with Remember Split) are still used by Tile. Use Tile Evenly for equal-sized tiles while keeping your saved splits. |
| Resize neighbours to fill the display | On | Neighbours follow a resized window's edges. Needs **Learn from my adjustments** on. |
| Rebalance neighbours after snapping | On | When you snap a tiled window with the ring, a shortcut or by dragging it to an edge, its neighbours resize to fit beside it. Needs **Learn from my adjustments** on. |
| Rebalance on | Tiled displays only | Where snapping rebalances neighbours. **Every display** includes displays that aren’t tiled yet. Needs **Rebalance neighbours after snapping** on. |
| Learn splits from Ring and shortcut snaps | On | Remembers the arrangement after a snap has rebalanced its neighbours. Needs **Rebalance neighbours after snapping** on. |
| Drag a tiled window onto another to swap them | On | See [Swapping two windows](#swapping-two-windows). Works whatever the other switches are set to. |
| Fill the space when a window closes | Your choice in setup | The remaining apps use their saved split or remembered sizes. A nearby recently used window can fill the gap when there’s no useful size history. Needs **Learn from my adjustments** on. |
| When a window is minimised | Re-tile remaining windows | Re-tile: the rest cover its space as for a close, and the window fits back in when restored. **Leave the space empty**: nothing moves. Needs **Fill the space when a window closes** on. |
| When a window closes but its app keeps running | Re-tile remaining windows | The same two choices as the minimise row, for a window that closes while its app keeps running. Re-tile: the rest cover its space. **Leave the space empty**: nothing moves. Needs **Fill the space when a window closes** on. |
| When a corner window closes | Expand the stacked window | For one of two windows stacked in a column. **Expand the stacked window**: the other takes the whole column. **Restore the saved split**: the remaining apps go back to their split, if there is one. Needs **Fill the space when a window closes** on. |
| Make room when a window opens | Your choice in setup | A new window joins a tiled group, using your split for those apps or the default layout for that display. Needs **Learn from my adjustments** on. |
| Make room on | Every display | Starts a layout on an untiled display when you open an app beside another: their split or the default layout for that display. **Also wherever the apps have a split** needs a split for exactly those apps. **Displays already tiled** only makes room on displays with a tiled group. |
| Wait before tiling a new app | 0 | How long a window opened beside tiled windows must stay open before Tessera uses the default layout (up to 60 seconds). Apps you've arranged together before skip this wait: they take their split once the window has opened, usually within a second or two. 0 adds no extra wait, though starting a layout on an untiled display still takes about a second. Needs **Learn from my adjustments** and **Make room when a window opens** on. |
| When a new window won’t fit in a row | Keep the group intact | **Keep the group intact** leaves the tiled windows as they were. **Arrange in a grid** tries more than one row. Needs **Make room when a window opens** on. |
| Snap back immediately when a layout won’t fit | Off | When off, windows glide back to where they were. When on, they go back at once. |
| Restore last order | Off | When off, windows in a saved row or portrait column keep their current order and take their app's learned **size**. Other shapes, including a 2 × 2 grid, return to their saved positions. When on, each app goes back to its exact learned **position**. |
| Empty space when order changes | Stays in place | When Tessera keeps a new window order, the gap either stays between the same two positions in the row (**Stays in place**) or moves with the window it sat beside (**Follows its neighbour**). With **Restore last order** on, the saved windows and gaps return to their original positions. |

Below the settings, **Learned splits** lists each display once, with how many splits it holds. A display that isn't connected is labelled **Not connected**. **Manage…** opens that display's splits: search by app, click a split's **⊖** to forget it, or select several and press Delete. **Forget All on This Display…** clears one display; **Forget All…** in the pane clears every display. The next Tile All Windows uses the display’s group layout for those apps.

---

## 7a. Named layouts

A named layout remembers where your windows are under a name you choose, such as Writing, Coding or Meeting.

1. Put your windows where you want them.
2. Open **Settings › Splits › Named layouts** and choose **Save Current Arrangement…**.
3. Type a name and press Return.

**Apply** a layout from **Layouts** in the menu bar, from Settings, or with its own shortcut. Tessera moves the windows that are open to their places. It never opens, closes, minimises or hides anything, and windows the layout doesn’t mention stay where they are. The **⋯** beside each layout renames it, updates it to the current arrangement, sets its shortcut or deletes it. Tessera asks before it updates or deletes one. Renaming a layout keeps its shortcut; deleting it removes the shortcut. You can keep up to 50.

- **What is saved.** Each window’s app, display and position. Never its title, its contents or a file name. Layouts are part of your settings, so an exported settings file includes them.
- **What is left out.** Excluded apps, sheets, dialogs, and windows that are minimised, hidden, full screen or on another Space. Tessera doesn’t save them in a layout or move them.
- **Several windows of one app.** A layout treats them alike. A window already in one of the places stays there, and the others each go to the nearest place. If there are more windows than places, the front-most ones are used.
- **When a display changes.** Positions are shares of the display’s usable area, so a layout still fits after you change the resolution, the Dock, or the gap and padding.
- **When a display isn’t connected.** Windows saved on it stay where they are, and the message says so. If the same app also has a place on a connected display, Tessera can’t tell which of its windows belongs where, so it leaves them alone unless one is already in place. There is one exception: if the whole layout was on one display and only one display is connected now, Tessera uses that one.
- **When an app won’t take the size.** It goes to its place and keeps the size it allows, and the message says so.

---

## 7b. Restore My Desk

**Restore My Desk** puts your windows back where they last settled: after you unplug a display, restart your Mac or have a messy afternoon. Choose it from the menu bar or **Settings › Splits**, or give it a shortcut in **Settings › Shortcuts**. It never runs by itself.

Tessera keeps the last **5** arrangements for each set of connected displays, so your desk and your laptop on its own are kept apart. An arrangement counts once no window has moved for **10 minutes**, and is added only when it really differs from the one before.

- **The first time**, it goes to the newest arrangement that differs from what’s on screen.
- **Again**, with nothing else moved in between, it goes back one further. At the oldest, it says so.
- **If an app wouldn’t move its window**, the next press tries that arrangement once more, then goes further back.
- **Once anything else moves a window**, it starts from the newest again. That includes you, a Tessera command, Undo, Redo and automatic tiling.

The message says when the arrangement is from: "Desk from 9:40 am: 7 of 8 windows back in place". Going back never changes what is remembered. **⌃⌥Z** returns to where things were before that press.

When displays connect or disconnect, or your Mac wakes, macOS and apps move windows around. Tessera doesn’t remember those positions until you move the windows yourself, by dragging or with a Tessera command, and then only where that move left them. It doesn’t notice moves made with macOS’s own window menu, its tiling shortcuts or a double-click on a title bar.

It skips a window it isn’t sure of and says so, for example "1 skipped: Preview isn’t open". While an app stays open, Tessera recognises each of its windows. Once the app or your Mac has restarted, it can only be sure when the app had one window and has one now, on any Space, so an app with several windows is skipped. For that case, use a [named layout](#7a-named-layouts). Windows that are minimised, hidden, full screen or on another Space are left there. When there’s nothing to put back, it says so.

What it remembers is each window’s app, display and position, and never a title. It is kept in `~/Library/Application Support/Tessera/desks.json`, stays on this Mac and is never part of exported settings.

- **Remember where windows settle** (on by default) stops or starts remembering. Turning it off keeps what is already stored.
- **Forget Remembered Desks…** deletes the file, after asking, and tells you if it couldn’t. Your windows stay where they are. Your named layouts stay.

For both features:
- One **⌃⌥Z** puts every window back, and **⌃⌥⇧Z** after that puts them where the layout or desk had them.
- A window you are dragging, or move while Tessera is getting ready, stays where you put it.
- Only windows that really moved are counted. If none did, the message says so.
- Automatic tiling takes the result as it stands and doesn’t rearrange it.
- Both still work while **Pause Automatic Tiling** is on.

---

## 8. Undo and Redo

**⌃⌥Z** (or **Undo Last Move** in the menu bar) puts back the most recent move. Each press goes one step further back, up to 500 steps.

One step can cover several windows:
- a whole tile
- the neighbours that followed a resize
- the windows that filled a closed window's space
- two windows that swapped
- everything a named layout or Restore My Desk moved

A window you dragged to an edge or onto another goes back to where it was before the drag.

**⌃⌥⇧Z** (or **Redo Last Move**) puts back what the last Undo took away, along with any split that Undo removed. Undo three times and you can redo three times, in order. You can undo a redone move again.

As in other Mac apps, any new move clears Redo: another Tessera command, automatic tiling, or moving one of those windows yourself. A command that moves nothing keeps it. When there is nothing left to redo, Tessera says **Nothing to redo** and moves nothing. If a newer move is still under way, it says **Wait for the current move to finish**. If a window doesn't end up back in place, Tessera says which app it belongs to. If the app wouldn't take it, you can try again.

**Updating from an earlier version:** Redo gets ⌃⌥⇧Z only if you don't already use those keys in Tessera. If you do, your shortcut stays as it is, and you can give Redo other keys in **Settings › Shortcuts**. Once you delete the shortcut, it stays deleted unless you choose **Restore Defaults**.

---

## 8a. What Just Happened?

Tessera can explain what it just did. A card appears beside the windows involved, the rest of the display dims, and those windows are outlined. The card says what happened in plain words and offers a fix where there is one.

**On its own:** the first time something new happens (your first tile, your first learned split, neighbours following a resize, windows filling a closed window's space), and when something surprising happens (some windows wouldn't move, an arrangement couldn't be saved as a split). Surprises show the card without the dim. Tips appear only for things you did with the ring, a hotkey, the menu bar or a drag; never for the command line, URLs, AppleScript or Shortcuts. They never take the keyboard: keep typing and the card goes away. They also close when you click into another app, press Esc, or leave the first card untouched for 12 seconds. A "Try it" step is the exception: it waits for your drag, so typing or clicking another window doesn't close it. Esc or **Skip** does, and one that appeared on its own also closes after 60 seconds. Any card closes when you switch Space, its display goes away, the Mac sleeps or Accessibility is turned off, and a first-time tip cut short this way can show again.

**On request:** press **⌃⌥/** (by default), or choose **What Just Happened?** from the menu bar, to explain the latest event, whatever started it. The card then takes the keyboard: Tab moves between its buttons, Return presses the highlighted one, Esc closes it. **‹ ›** (or ← →) step through the last 30 events, and each card says how long ago its event happened. Ring and shortcut snaps, cycles and Undo are included here, but never show a card on their own.

After your first **⌃⌥T** with Dia, Claude and Codex in a row:
1. **Tiled in equal shares.** No split for these apps yet, so each got a third. Choose **Show Me More**.
2. **Try it: drag this edge.** The seam between Dia and Claude pulses. Drag it; Claude and Codex move with it. **Skip** ends the tour.
3. **Claude and Codex followed.** Tessera saved this as your split. **Undo** puts the split back as it was and tiles the windows again.

The buttons only act on the windows the card is about. If a window was closed and replaced, even by another window from the same app, the card reads "These windows have changed since then." and nothing moves. **Forget This Split** forgets the split the card describes, not whatever is on screen now, and its card offers **Undo**. `tessera explain` opens the card from the command line.

**Settings › Motion & Feedback › Tips:**

| Setting | Default | Meaning |
|---|---|---|
| Show tips on their own | On | Off: cards only appear when you ask. The card's **Don't show tips** turns this off too. |
| Dim the screen behind tips | On | Off: every card, including one you ask for, shows without the dim and outline. A "Try it" step still shows its pulsing edge. |

**Show Tips Again** (shown once tips have been seen) lets every first-time tip show once more. What Just Happened? (⌃⌥/ by default) and the menu item work whichever way these are set. Rebind its shortcut in **Settings › Shortcuts**; hide the menu item in **Settings › General › Menu bar › Customise menu items**.

---

## 9. The menu bar menu

| Item | What it does |
|---|---|
| Studio Display · 3 windows tiled | The display you’re using and how many of its windows are tiled. Reads "Accessibility not granted" until you allow it, and "Tessera can't read the trigger" when Accessibility is allowed but macOS still won't let Tessera read it (usually a stale entry from an older build). **Finish Setup…** shows in both cases, and while setup is unfinished. It opens the page you left, or the Accessibility step if permission stopped working. "Paused while entering a password" means a password field has the keyboard. |
| Resume Shortcuts | Shown only while shortcuts are off. Turns them back on. |
| Undo Last Move | Same as ⌃⌥Z. |
| Redo Last Move | Same as ⌃⌥⇧Z. Greyed when there is nothing it can redo. |
| What Just Happened? | Same as its hotkey (⌃⌥/ by default): explains the latest thing Tessera did. |
| Tile All Windows | Same as ⌃⌥T: tiles the windows on this display. |
| Restore My Desk | Goes to the newest remembered arrangement for the connected displays that differs from what’s on screen. Choose it again to go back one further. See [Restore My Desk](#7b-restore-my-desk). |
| Layouts › | Your [named layouts](#7a-named-layouts), then **Manage Layouts…**. Shown once you’ve saved one. |
| Snap Front Window › | Remember Split and Tile Evenly, then every layout (Maximise, Centre, halves, quarters). At the end, **Last Window** arranges a window that is alone on its display, and **Undo and Don’t Auto-Tile** takes back the latest automatic tile and leaves that app alone from then on. Both are greyed when they don’t apply. |
| Columns › | One More Column, One Fewer Column, then the column counts (see [Columns and displays](#3-columns-and-displays)). The current count is ticked. Counts the front window’s display doesn’t allow are greyed, as are One More and One Fewer at the ends of the range. Your choice changes that display, even if another window comes to the front first. |
| Don’t Tile Safari | Names the app in front. Ticked when Tessera leaves that app out of automatic tiling; choose it again to undo that. The same list is in **Settings › Excluded Apps**. |
| Pause Automatic Tiling | Stops Tessera tiling by itself when windows open, close or are minimised, or after sleep. Your own snaps and tiles still work. Ticked while on. Greyed when there is nothing to pause: **Learn from my adjustments** is off, or both **Fill the space when a window closes** and **Make room when a window opens** are off. It lasts until you choose it again or quit Tessera. Resuming leaves your windows where they are, and waits a moment if you’ve just resized one so that isn’t lost. |
| Settings… | Opens Settings (⌃⌥⌘, by default; ⌘, while the menu is open if you clear that hotkey). Settings is always available. |
| Shortcuts… | Opens Settings › Shortcuts. Off on a new install. |
| Update Available… | Shown when a new version is waiting. **Check for Updates…** can stay in the menu all the time, but is off on a new install. |
| Quit Tessera (⌘Q) | Quits. |

Nothing appears, disappears or moves while the menu is open. An item that needs a moment to check starts greyed and is enabled in place.

Each item shows its hotkey at the right edge, the way any Mac menu does, and follows any change you make in **Settings › Shortcuts**. Items with no hotkey show none. Pausing global hotkeys also hides their menu labels. **Show each item's shortcut** controls the labels while global hotkeys are enabled.

The icon turns into a warning triangle when Accessibility isn't granted. Otherwise it always shows the picture you chose, with a small badge for anything that needs you:

| Badge | Means |
|---|---|
| Pause disc, bottom-right | Hotkeys are off (**Settings › Shortcuts**). Holding the trigger still opens the ring. |
| Dot, top-right | An update is waiting. |

Choose which items show, and the icon's picture, in **Settings › General › Menu bar**. If you used Tessera before new installs started without **Shortcuts…** and **Check for Updates…**, both stay in your menu until you turn them off there or use **Restore Defaults**. For the version, links and **Report an Issue**, open **About** at the foot of the Settings sidebar.

> If you hide the menu bar icon, open Tessera from Finder or Spotlight to reach Settings.

---

## 10. Settings, pane by pane

Open Settings with **⌃⌥⌘,**, from the menu bar, or by opening Tessera again. It opens at 1100 × 740 pt where the display has room. The sidebar sits beside the settings form. A live example appears on panes that change what you see. Use the sidebar button (**⌃⌘S**) to switch between names and icons. The icon rail appears automatically when space is limited. Hover an icon to see its name. Use Tab to focus the sidebar and ↑ or ↓ to step through its panes.

![The General pane with the sidebar collapsed to a column of icons](images/settings-floating-light.png)

| Sidebar group | Panes and shortcuts |
|---|---|
| *(top)* | General **⌘1** |
| Controls | Ring **⌘2**, Shortcuts **⌘3**, Cycles **⌘4** |
| Windows | Displays **⌘5**, Splits **⌘6**, Excluded Apps **⌘7** |
| Presentation | Appearance **⌘8**, Window Preview, Motion & Feedback **⌘9** |
| System | Updates, Advanced |

Click Tessera’s name and version at the foot of the sidebar (or press **⌘0**) to open **About**. Press **⌘F** to search Settings. Use ↑ or ↓ and Return to open a result. The [Settings map](SETTINGS-MAP.md) lists each control and its home.

### Live Preview

Ring, Cycles, Displays, Splits, Appearance, Window Preview and Motion & Feedback include visual examples. Point to a visual control, edit its value or open it from search to see the effect. VoiceOver offers **Show in live preview** on those controls. Use **⌥⌘P** to hide or show Live Preview. It appears beside the form or, on narrow screens, below it. Expand the preview to see the same example at a larger size.

In **Motion & Feedback**, select a snap speed to see the sample window move. Select a preview transition to see its translucent destination move while the window stays put. Ring selection demonstrates the change between directions, and **Stays for** demonstrates the lifetime of a sample message. These examples play automatically when selected or edited. With macOS Reduce Motion enabled, automatic demonstrations stay still.

General, Shortcuts, Excluded Apps, Updates, Advanced and About give the full width to their controls and inline help. To try an assigned layout shortcut, open its editor and choose **Preview Layout**. The demos run inside Settings. **Appearance › Ring › Show on Screen** still displays an explicit sample on your desktop.

### General

![Settings › General: Launch at login, Keep Settings on top, and the menu bar icon choices](images/settings-general.png)

**Grant Accessibility…** appears here when permission is missing. **Startup** controls launch at login. Approve a pending login item in System Settings › General › Login Items. **Menu bar** controls icon visibility, style, shortcut labels and (under **Customise menu items**) which commands appear.

**Settings window** controls window stacking and (on macOS 26 or later) Apple Intelligence search, which is off until you turn it on. **Keep Settings on top** is on by default, so Settings stays above other standard windows. Turn it off to use ordinary stacking.

### Ring

![Settings › Ring: the trigger chord, the eight directions and the gesture switches, with a live preview of Maximise](images/settings-ring.png)

**Trigger** records the modifier chord. Select the recorder and press Delete for the default. Use **Directions** to select a layout for any of the eight directions. **Gestures** contains flick, point, click to span, scroll to change columns and tap to tile. **Drag to snap** places windows you drag to an edge (see [Drag to snap](#drag-to-snap-off-by-default)). **Ring keyboard** controls keyboard selection and lists the keys. **Size and gesture zones** (collapsed by default) sets radius, thickness, point threshold and the landscape bands. Use [Appearance](#appearance) for the Ring’s look and [Motion & Feedback](#motion--feedback) for selection animation.

### Shortcuts

Enable, record and edit global shortcuts. See [Hotkeys](#4-hotkeys).

### Cycles

Choose **Next Layout** in Live Preview to step through the selected cycle and return to its first layout. To use it with a real window, choose **Set Shortcut…** next to the cycle and record the keys in Shortcuts. The draft is saved only when you record a shortcut. See [Cycles](#5-cycles).

### Displays

Choose columns or portrait rows, gap and padding for each connected display. **Automatic spacing** sets the gap and padding for current and future displays using automatic settings. **Automatic column sizing** (collapsed by default) sets the width range, minimum portrait row height and column limit for the Ring’s pointing grid.

**Group tiling layout** uses the display’s available space and its own limits. In **Advanced group tiling**, the default **Minimum tile width** is 640 pt and **Minimum tile height** is 400 pt. **Maximum tiling columns** starts at 8 and **Maximum tiling rows** at 3. Choose **Full-height tile side** to put the long tile on the left or right in a three-window landscape grid, or leave it on **Automatic** to let Tessera choose by window position. These settings affect group tiling and automatic joins. The Ring keeps its separate pointing grid.

**Restore Group Defaults** resets the group layout, its limits and full-height tile side. **Use Automatic** resets the entire display profile, including columns, gap, padding and group settings. Select a group tiling control to see its effect with sample windows in Live Preview.

Identical displays get separate profiles when macOS gives each a distinct identifier. A profile or learned split saved for a named display follows it when its twin is unplugged. Older singleton settings stay saved under their original identifier. If macOS reports two displays with the same identifier, Tessera can still target either by its current window, pointer or display number. Those displays use automatic sizing and cannot save individual profiles, learned splits or a specific-display binding. When two screens report the same hardware identifiers and UUID, Tessera cannot tell which physical screen was swapped in while the app was closed.

### Splits

Control when Tessera learns layouts, follows manual resizes, rebalances neighbours after snapping, swaps windows dropped on each other, handles closed or minimised windows and makes room for new ones. Edge-case behaviours sit inside collapsible **Snap rebalancing options**, **Closing and minimise rules** and **New window and overflow rules** sections, and search (**⌘F**) expands them automatically. Manage learned layouts by display. **Named layouts** and **Restore My Desk** are near the end of the pane, above **Restore Defaults**. See [Named layouts](#7a-named-layouts) and [Restore My Desk](#7b-restore-my-desk). **Restore Defaults** keeps your learned splits, named layouts and remembered desks.

Each switch and its default is listed under [Learned splits](#7-learned-splits). For **Empty space when order changes**, Live Preview marks the gap and shows both outcomes, including while **Restore last order** takes precedence.

### Excluded Apps

**Never auto-tile** keeps floating utility or dictation apps out of automatic tiling while still allowing manual snaps. **Ignore completely** turns off Tessera completely while an app is in front, letting your trigger and shortcuts pass through untouched.

### Appearance

- **Tessera windows** offers Match System, Light and Dark for Tessera’s own windows.
- **Theme** offers Default, Minimal, Glass and your saved themes. Use **Save as Theme…** to save the current look under a name, or expand **Customise colours** to edit individual colours for the Ring, preview, label, outline and dimming.
- **Ring** controls visibility, action captions, layout pictures or arrows, the pointing boundary, frosted material and **Show on Screen** (which previews the Ring and a target frame for three seconds). Gestures remain available when you hide the Ring.
- **Grid and hints** controls grid lines, column numbers and the click-to-span hint. **Show the hint again** appears once the hint has been seen.

**Restore Defaults** returns the window appearance, palette and Ring look to their defaults. Your saved themes and Window Preview settings are kept.

### Window Preview

- **Preview** offers Tinted box, Window snapshot or App icon. Snapshot mode needs Screen Recording. This section also controls fill opacity, border width and rounding.
- **Label** controls whether the preview displays its size, slot name or both, and whether the label appears at the centre or bottom.
- **Around the preview** has **Dim the windows the preview covers**, **Dim strength**, **Outline where the window is now (dashed)** and **Outline where neighbours will move**.

### Motion & Feedback

- **Animate Ring selection** is on by default. Turn it off for a stationary selection marker. This control is separate from window glides and preview transitions.
- **Snap speed** offers Instant, Snappy (0.12 s), Smooth (0.2 s), Fluid (0.3 s) and Relaxed (0.45 s). Expand **Custom duration** to choose any duration from instant to one second.
- **Preview transition** animates the destination frame between selections. Use **Transition duration** to set how long this takes. Zero makes the change instant.
- **Messages** controls the position and duration of on-screen confirmations, plus **Preview Shortcut**. **Tips** controls coach cards and their dimming. **Spoken feedback** controls VoiceOver announcements while selecting a layout. See [What Just Happened?](#8a-what-just-happened).

With **Reduce Motion** on in System Settings › Accessibility › Display, the Ring’s marker stays still and the windows and preview move instantly.

### Updates

Check when Tessera last looked for an update and choose **Check for Updates** to check immediately. Configure automatic checks, their frequency, automatic downloading and installation, and whether to include beta versions. A beta build always receives betas. Checks are weekly by default, and automatic installation and beta versions are off.

### Advanced

Use **Command-line tool** to install or reinstall the `tessera` link in `~/.local/bin`. **URL automation** contains the local opt-in for links. **Settings files** exports JSON and imports it after validation and backup. macOS login registration and the URL automation opt-in stay local to this Mac. See [Automation](#11-automation).

### About

Open About by clicking Tessera’s icon and version at the foot of the sidebar (**⌘0**). Find the version, build and project links, and use **Copy version** beside the version number to include it in a support or security report.

---

## 11. Automation

Every surface runs the same commands as the ring and hotkeys.

### Command line

Install it from **Settings › Advanced › Install Command-Line Tool**. If your shell can't find `tessera`, add `~/.local/bin` to your PATH.

```bash
tessera apply --cols 2-4 --band top      # columns 2 to 4, top half
tessera apply --cols -1                  # the last column
tessera action leftHalf
tessera cycle left
tessera columns --set 6 --display 2
tessera columns --delta -1
tessera move next
tessera tile                             # learned split or display’s group layout
tessera tile evenly
tessera layout Writing                   # move open windows to a named layout's places
tessera remember                         # save the current arrangement
tessera explain                          # open What Just Happened? for the latest event
tessera forget [--display D]             # forget the learned split for the apps on the display now
tessera undo
tessera redo                             # put back what the last undo took away
tessera displays --json
tessera window --json                    # the front window's app and frame
tessera settings open
tessera settings export ~/tessera.json
tessera settings import ~/tessera.json
tessera --version
tessera --help
```

- `--display` accepts `current`, `cursor`, a number (left to right, from 1) or `id:KEY`.
- Negative columns count from the right: `-1` is the last. Use `..` for ranges with negatives, as in `-2..-1`. Column 0 is rejected, and a range can't mix positive and negative columns, so `-1..2` and `2..-1` are errors.

**Exit codes:** a script can check `$?`.

| Code | Meaning |
|---|---|
| 0 | The command succeeded. |
| 1 | The command failed, or Tessera's reply couldn't be read. Also: the socket path is too long for a Unix socket, or the socket couldn't be created. |
| 2 | Usage error: the command or its arguments weren't understood. The usage is printed. |
| 3 | Tessera isn't running, or the connection to it dropped. |
| 4 | A connection, request, app startup, command or reply timed out. Read the message before retrying because a command can still finish after a timeout. With `--json`, the reply includes `"errorCode":"timeout"`. |

### URL scheme

```bash
open "tessera://apply?cols=2-4&band=top"
open "tessera://tile"
```

For safety, URLs can't read or write files or query state. `displays`, `window`, `settings export` and `settings import` aren't available this way, and neither is `forget`. `explain` and `layout` are, as in `tessera://layout/Writing`.

Automation can apply a named layout, but can’t save, change or delete one. **Restore My Desk** isn’t available to automation at all: only you can start it.

### AppleScript

```applescript
tell application "Tessera" to apply columns "2-4" band top
tell application "Tessera" to tile evenly
```

Commands: apply columns, perform action, run cycle, set columns, change columns, move to display, tile all windows, tile evenly, apply layout, remember split, forget split, explain, undo move, redo move, list displays, describe window, open settings. Open Tessera's dictionary in Script Editor for the full syntax.

### Shortcuts and Spotlight

Search for "Tessera" in the Shortcuts app. Actions: Apply Columns, Perform Action, Run Cycle, Set Columns, Change Columns, Move to Display, Tile All Windows, Tile Evenly, Apply Layout, Remember Split, Forget Split, What Just Happened?, Undo Move, Redo Move, List Displays, Describe Window, Open Settings.

---

## 12. Troubleshooting

| Symptom | Fix |
|---|---|
| Holding the trigger does nothing | Allow Accessibility (the menu bar icon shows a warning triangle until you do). Also check that the front app isn't in Excluded Apps, and that Ring › Gestures or the Ring keyboard is on. |
| "This app is excluded in Tessera settings" | Remove the app in Settings › Excluded Apps. |
| Windows don't make room or fill gaps by themselves | In Settings › Splits, turn on **Learn from my adjustments**, then **Make room when a window opens** or **Fill the space when a window closes**. Check that **Pause Automatic Tiling** isn't ticked in the menu, and that **Don't Tile** isn't ticked for that app. |
| A whole tile stays empty after an app quits | Check **What Just Happened?** with **⌃⌥/**. Dismiss any window covering the tiles. If the gap remains, choose **Snap Front Window › Tile Evenly**. Check for a minimised or hidden window before using its space. |
| The menu says "Paused while entering a password" | Finish with the password field, or click elsewhere. |
| Dragging to an edge does nothing | Turn on **Snap windows dragged to a screen edge** in Settings › Ring › Drag to snap. Where macOS tiles that edge itself, see [Drag to snap](#drag-to-snap-off-by-default). |
| Accessibility is on but still not granted | Choose **Fix Permission** in setup, in **Settings › General** or in the alert, then grant again. |
| The preview is a plain box, not a picture | Choose Window snapshot in Settings › Window Preview and allow Screen Recording. macOS asks you to quit and reopen Tessera. |
| You keep slipping into pointing | Raise the point threshold in Settings › Ring › Size and gesture zones. |
| Tile uses an old layout you no longer want | Forget it in Settings › Splits, or use Tile Evenly. |
| A hotkey shows a warning | It clashes with a macOS shortcut. It still works, but pick another key if the system one matters to you. |
| Windows jump instead of gliding | Reduce Motion is on, or Snap speed is set to Instant. |

### Settings file

Settings are kept in `~/Library/Application Support/Tessera/settings.json`.

- **A value this version can't use**, or one out of range, goes back to its default and everything else is kept. A copy of the original file is saved beside it as `settings.pre-repair-<date>.json`, and Tessera shows a notice listing what changed.
- **A file saved by a newer Tessera** is left untouched. Tessera starts with defaults and doesn't save changes until you update Tessera.
