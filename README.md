# Tessera

A window manager for macOS that fits its grid to each display. Hold a key chord, flick or point, and the front window snaps into place.

![The Tessera ring in dark and light themes: ready, pointing at the right half, and keyboard selection of columns 2 to 3](docs/images/ring-states.png)

Tessera is free, open source (GPL-3.0) and in public beta. It needs macOS 15 Sequoia or later.

## Features

- **Flick or point.** Hold the trigger chord (Left Control + Left Option + Left Command by default). A short flick picks a half, quarter, Maximise or Centre. Ripple + Orbit follows your selection with a short accent arc and a lift across neighbouring icons. Slow down or pause beyond the icons to point at a column.
- **A grid per display.** Column counts come from each display's usable size. A 14" MacBook gets halves and quarters; a 49" 32:9 ultrawide starts at five columns. Scroll while holding to change the count, and Tessera remembers it per display. Click while pointing to span several columns.
- **A clear preview.** Before you let go, Tessera shows where the window will land and how big it will be. It outlines the window that's about to move, and where its neighbours will go.
- **Drag if you like.** Turn on Drag to snap to drop a window at a screen edge or corner. Drag a tiled window onto another to swap them.
- **Tile every window.** Tile All Windows and Tile Evenly arrange a whole display at once. Tessera learns the splits you adjust by hand and reuses them.
- **Layouts you can bring back.** Save an arrangement as a named layout. **Restore My Desk** puts windows back where they last settled.
- **You decide what moves by itself.** A new install leaves your windows where they are when apps open and close, unless you choose otherwise in setup. **Pause Automatic Tiling** and **Don't Tile** in the menu stop automatic tiling for now, or for one app.
- **Undo, redo and explain.** ⌃⌥Z undoes a move and ⌃⌥⇧Z puts it back. **What Just Happened?** in the menu bar says what Tessera just did and why.
- **Keyboard first.** Every action has a hotkey, and the open ring works with arrow keys, numbers, Return and Esc.
- **Automation.** Move and tile windows through the command-line tool, URL links, AppleScript or Shortcuts. The CLI also supports settings files and queries.
- **Yours to change.** Trigger, hotkeys, cycles, column counts, colours, themes and motion are all settings. Export and import them as one JSON file.

![Tessera Settings, Ring pane in dark appearance: the trigger chord, the eight directions and the gesture switches, with a live preview of Maximise on the right](docs/images/settings-ring-motion.png)

Settings shows a live example beside the controls that change what you see, or in the **⌥⌘P** drawer on narrow screens. The window stays above other apps by default. Change that in **General › Settings window › Keep Settings on top**. See the [User Guide](docs/USER-GUIDE.md) and [Settings map](docs/SETTINGS-MAP.md).

## Install

1. Download the latest `Tessera-….zip` from [Releases](https://github.com/prabeshbhetwal/tessera/releases) and move `Tessera.app` to Applications.
2. The beta is not notarised by Apple yet, so macOS blocks the first launch. Open it once, then go to System Settings › Privacy & Security and choose **Open Anyway**.
3. Grant Accessibility when Tessera asks. That's the only required permission.
4. Follow setup. It has you move a real window, then asks whether Tessera may tidy up by itself. [Getting started](docs/USER-GUIDE.md#1-getting-started) covers each step.

Tessera checks for updates in the background and installs them from the menu bar.

## Permissions

- **Accessibility (required):** to read, move and resize other apps' windows.
- **Screen Recording (optional).** Window Preview uses this permission for snapshots. A tinted box appears while permission is unavailable.

## Privacy

Tessera has no accounts, and it sends no reports unless you turn them on. Settings, named layouts and what Restore My Desk remembers stay on your Mac.

- **Update checks** fetch a feed from GitHub (`raw.githubusercontent.com`). GitHub sees your IP address and Tessera's version, as with any download.
- **Window snapshots** are drawn on your Mac for the preview and discarded. They are never saved or sent.
- **Crash and performance reports** are off until you turn on **Settings › General › Send crash and performance reports**. The switch applies to this Mac only and isn't part of exported settings.
  - **What they hold:** crashes, hangs and errors in Tessera, which kinds of command you use (such as "tile windows"), how long they take, your Mac's model, your macOS and Tessera versions, and a random ID.
  - **What they leave out:** window titles, other apps' names, file names, layout names, your settings, your name and your location. Tessera tells Sentry not to store your IP address or look up where you are.
  - **Where they go:** [Sentry](https://sentry.io), in the United States. Turning the switch off deletes reports still waiting on your Mac.
- **Feedback** you write with **Send Feedback…** goes to Sentry too, with your email address if you add one, and your Mac's language and time zone. The button shows while reports are on.

## Keyboard

**While the ring is open:**

| Key | Action |
|---|---|
| ← / → | Move one column |
| ⇧← / ⇧→ | Extend the span |
| ↑ / ↓ | Bottom, full or top band |
| 1–9 | Jump to that column |
| = / − | Change the column count |
| Tab / ⇧Tab | Next or previous display |
| Return | Apply |
| Esc | Cancel |

On a portrait display, ↑ / ↓ move between rows and ⇧↑ / ⇧↓ extend the span.

**Hotkeys** (default bindings; change them in Settings › Shortcuts):

| Key | Action |
|---|---|
| ⌃⌥← / ⌃⌥→ | Cycle: half, edge column, two columns |
| ⌃⌥↑ | Maximise |
| ⌃⌥↓ | Centre |
| ⌃⌥1–9 | Column 1 to 9 |
| ⌃⌥= / ⌃⌥− | One more or one fewer column |
| ⌃⌥N / ⌃⌥P | Next or previous display |
| ⌃⌥T | Tile All Windows |
| ⌃⌥Z | Undo Last Move |
| ⌃⌥⇧Z | Redo Last Move |
| ⌃⌥/ | What Just Happened? |
| ⌃⌥⌘, | Open Settings |

In Settings, ⌘1–9 open the established panes (⌘9 opens Motion & Feedback) and ⌘0 opens About. Use ⌘F or the sidebar for Window Preview, Updates and Advanced. The sidebar is one Tab stop with ↑ and ↓ navigation. See the [Settings map](docs/SETTINGS-MAP.md).

## Automation

Install the command-line tool in **Settings › Advanced › Command-line tool**. It links `tessera` into `~/.local/bin`.

```bash
tessera apply --cols 2-4 --band top     # columns 2 to 4, top half
tessera action leftHalf
tessera cycle left
tessera columns --set 6 --display 2
tessera move next
tessera layout Writing                  # apply a named layout
tessera remember                        # remember the current split for Tile All Windows
tessera displays --json
tessera settings export ~/tessera.json
```

- For the **URL scheme**, enable **Allow URL automation** in **Settings › Advanced › URL automation**. The switch is off by default. Once enabled, links from websites and other apps can move windows or change layouts. The command `open "tessera://apply?cols=2-4&band=top"` places a window in the top half across columns 2–4.
- **AppleScript:** `tell application "Tessera" to apply columns "2-4" band top`
- **Shortcuts and Spotlight:** search for "Tessera" in the Shortcuts app.

## Roadmap

| | Status |
|---|---|
| Ring, display grids, preview, tiling and learned splits | In beta |
| Keyboard control and automation | In beta |
| Drag to snap, and swapping tiled windows by dragging | In beta |
| Named layouts and Restore My Desk | In beta |
| Layouts that restore by themselves when you dock | Planned |
| Moving windows across displays | In beta |
| Moving windows between Spaces | Planned |

## Build from source

Requirements: macOS 15, Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
swift test --package-path Packages/TesseraCore --scratch-path ~/Library/Caches/tessera-build/core-main
app="$(scripts/build-app.sh)"
open "$app"
```

`build-app.sh` generates the Xcode project, builds into `~/Library/Caches/tessera-build/` (codesign fails inside iCloud-synced folders) and prints the app's path. A build signed ad hoc may need Accessibility granted again after each rebuild.

The default is a Debug build: quick to rebuild, but unoptimised. To judge speed, animation or battery use, build with `scripts/build-app.sh --performance`, which optimises like a release for your Mac’s architecture. `CONFIGURATION=Release scripts/build-app.sh` makes the universal release build.

Checks that never move your windows:

```bash
bash scripts/verify-automation.sh
bash scripts/verify-ring-rendering.sh /tmp/tessera-ring-preview.png
bash scripts/verify-settings-preview.sh "$app"
bash scripts/verify-app-packaging.sh "$app"
bash scripts/verify-diagnostics.sh "$app"
```

For a Release build, `bash scripts/verify-release-symbols.sh "$app"` also checks that the app and command-line tool are stripped and match the dSYMs beside the app. dSYMs contain private paths: keep them off public places. CI sends a release's dSYMs to Sentry, so crash reports name functions, once the repository has a `SENTRY_AUTH_TOKEN` secret.

Pull requests that affect the app run the checks and a Debug build. The universal Release build runs on `main`, on release branches, when a pull request changes how Tessera is built or packaged, and when you start the **CI** workflow by hand. Feed-only runs verify the appcast signature and show that macOS checks were skipped.

### Releasing

1. Add a `## [<version>] — YYYY-MM-DD` section to [CHANGELOG.md](CHANGELOG.md) for a version newer than the signed feed. Land it on `main` and fast-forward a clean checkout to `origin/main`.
2. Push that commit to `release/v<version>`. Wait for `lint`, `test-and-build` and `release-build` to pass in the same push run attempt. Use **Re-run all jobs** if a retry is needed.
3. On the signing Mac, set `TESSERA_SPARKLE_TOOLS` to the pinned Sparkle distribution’s `bin` directory. Rehearse with the verified run ID. Add `--beta` for a pre-release.

   ```bash
   scripts/release.sh "$VERSION" --github-run "$RUN_ID" --dry-run
   ```

4. Repeat without `--dry-run` to sign and publish the checked archive at the exact release commit. The script prints the path to the separately signed feed.
5. Open a pull request with that feed. Check that the base appcast still matches the release commit and preserve the signed bytes through merge. Verify the served feed and ZIP after merging.

For a local rehearsal, use `--dry-run` without a run ID. Add `--notes /path/to/notes.md` to use a validated temporary notes file. The [1.0 checklist](docs/RELEASE-1.0.md) covers the installed update test.

### Project layout

- `Packages/TesseraCore`: pure Swift logic with no AppKit, covered by unit tests. Grid sizing, selection, the trigger state machine, the preview model, commands and settings. Its `TesseraIPC` target holds just the commands and the local socket, which is all the command-line tool links.
- `Tessera/`: the macOS app. `Services/` (event tap, displays, Accessibility, snapshots), `Overlay/` (ring and preview panels), `UI/` (settings and onboarding), `Automation/` and `Intents/`.
- `scripts/`: build, release and verification scripts.

## Licence

Tessera is free software under the [GNU General Public License v3.0](LICENSE), with no warranty. Bundled components are listed in [Third-party notices](THIRD-PARTY-NOTICES.md). To report a security issue privately, see [SECURITY.md](SECURITY.md).
