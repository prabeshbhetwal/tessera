# Tessera

A window manager for macOS that fits its grid to each display. Hold a key chord, flick or point, and the front window snaps into place.

![The Tessera ring in dark and light themes: ready, pointing at the right half, and keyboard selection of columns 2 to 3](docs/images/ring-states.png)

Tessera is free, open source (GPL-3.0) and in public beta. It needs macOS 15 Sequoia or later.

## Features

- **Flick or point.** Hold the trigger chord (Left Control + Left Option + Left Command by default). A short flick picks a half, quarter, Maximise or Centre. Ripple + Orbit follows your selection with a short accent arc and a lift across neighbouring icons. Slow down or pause beyond the icons to point at a column.
- **A grid per display.** Column counts come from each display's usable size. A 14" MacBook gets halves and quarters; a 49" 32:9 ultrawide starts at five columns. Scroll while holding to change the count, and Tessera remembers it per display. Click while pointing to span several columns.
- **A clear preview.** Before you let go, Tessera shows the window in its new spot with its size, dims the windows it will cover and outlines where it was.
- **Tile every window.** Tile All Windows and Tile Evenly arrange a whole display at once. Tessera learns the splits you adjust by hand and reuses them.
- **Undo and explain.** ⌃⌥Z undoes any move. **What Just Happened?** in the menu bar says what the last move did and why.
- **Keyboard first.** Every action has a hotkey, and the open ring works with arrow keys, numbers, Return and Esc.
- **Automation.** Move and tile windows through the command-line tool, URL links, AppleScript or Shortcuts. The CLI also supports settings files and queries.
- **Yours to change.** Trigger, hotkeys, cycles, column counts, colours, themes and motion are all settings. Export and import them as one JSON file.

Settings keeps the full form width for General, Shortcuts, Excluded Apps, Updates, Advanced and About. Layout and appearance controls have a live example beside the form, or in the **⌥⌘P** drawer on narrow screens. In Motion & Feedback, selecting a setting plays its effect automatically. The window floats above other apps by default. Change that in **General › Settings window › Keep Settings on top**. See the [User Guide](docs/USER-GUIDE.md) and [Settings map](docs/SETTINGS-MAP.md).

## Install

1. Download the latest `Tessera-….zip` from [Releases](https://github.com/prabeshbhetwal/tessera/releases) and move `Tessera.app` to Applications.
2. The beta is not notarised by Apple yet, so macOS blocks the first launch. Open it once, then go to System Settings › Privacy & Security and choose **Open Anyway**.
3. Grant Accessibility when Tessera asks. That's the only required permission.

Tessera checks for updates in the background and installs them from the menu bar.

## Permissions

- **Accessibility (required):** to read, move and resize other apps' windows.
- **Screen Recording (optional).** Window Preview uses this permission for snapshots. A tinted box appears while permission is unavailable.

## Privacy

Tessera has no analytics, no accounts and no telemetry. Settings stay on your Mac.

- **Update checks** fetch a feed from GitHub (`raw.githubusercontent.com`). GitHub sees your IP address and Tessera's version, as with any download.
- **Window snapshots** are drawn on your Mac for the preview and discarded. They are never saved or sent.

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
| Drag to snap | Planned |
| Saved layouts that restore when you dock | Planned |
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
```

For a Release build, `bash scripts/verify-release-symbols.sh "$app"` also checks that the app and command-line tool are stripped and match the dSYMs beside the app. dSYMs contain private paths: keep them on your Mac.

Pull requests run the checks and a Debug build. The universal Release build runs on `main`, on release branches, when a pull request changes how Tessera is built or packaged, and when you start the **CI** workflow by hand. Changes to only documentation or the appcast build nothing.

### Releasing

Pushing to `main` doesn't publish an update. Add a `## [<version>] — YYYY-MM-DD` section to [CHANGELOG.md](CHANGELOG.md), commit it, and from a clean checkout of `main` that matches `origin/main`:

```bash
scripts/release.sh 0.2.0
```

Release notes are extracted and validated from `CHANGELOG.md` automatically (pass `--notes /path/to/notes.md` to override with a standalone file). Use a version newer than every entry in `appcast.xml`. Add `--beta` for a beta or `--dry-run` to rehearse publishing. The script builds a snapshot of the selected commit, extracts the finished ZIP and verifies the packaged app. It signs and verifies both the ZIP and the updated appcast with the Sparkle key from the login keychain. Publishing uploads the verified ZIP to a GitHub release tagged at the build commit and pushes the signed feed. Keep private keys in the keychain.

What has to be true before Tessera is called 1.0: [docs/RELEASE-1.0.md](docs/RELEASE-1.0.md).

To compile a beta on GitHub Actions, push its source to a branch named `release/vX.Y.Z-beta.N`. CI builds and verifies the versioned bundle. After the successful source commit reaches main, pass `--github-run RUN_ID` to the release command and set `TESSERA_SPARKLE_TOOLS` to the pinned Sparkle distribution’s `bin` directory. The release command verifies the run, downloads its bundle, signs it with the existing Keychain identities and publishes the beta feed.

### Project layout

- `Packages/TesseraCore`: pure Swift logic with no AppKit, covered by unit tests. Grid sizing, selection, the trigger state machine, the preview model, commands and settings. Its `TesseraIPC` target holds just the commands and the local socket, which is all the command-line tool links.
- `Tessera/`: the macOS app. `Services/` (event tap, displays, Accessibility, snapshots), `Overlay/` (ring and preview panels), `UI/` (settings and onboarding), `Automation/` and `Intents/`.
- `scripts/`: build, release and verification scripts.

## Licence

Tessera is free software under the [GNU General Public License v3.0](LICENSE), with no warranty. Bundled components are listed in [Third-party notices](THIRD-PARTY-NOTICES.md). To report a security issue privately, see [SECURITY.md](SECURITY.md).
