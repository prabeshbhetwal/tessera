import AppKit
import TesseraCore

@MainActor
final class Checks {
    private var failures = 0
    func expect(_ passed: Bool, _ claim: String) {
        print((passed ? "PASS: " : "FAIL: ") + claim)
        if !passed { failures += 1 }
    }
    func finish() { if failures > 0 { print("\(failures) failed"); exit(1) } }
}

/// The menu over made-up answers. Late ones wait until `answer()`.
@MainActor
final class MenuFixture {
    let model: SettingsModel
    private(set) var menu: MenuBarMenu!
    var ran: [Command] = [], stopped: [String] = []
    var front: (bundleID: String, name: String)? = ("com.apple.Safari", "Safari")
    var canRedo = true
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var answered = false
    static let display = DisplayContext(
        id: DisplayID(vendor: 1, model: 2, serial: 3, uuid: nil), visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
        range: ColumnRange(minCols: 2, maxCols: 4, defaultCols: 3, maxRows: 2, isPortrait: false),
        profile: DisplayProfile(columns: 3, gap: 8, padding: 8))
    static let portrait = DisplayContext(
        id: DisplayID(vendor: 1, model: 2, serial: 4, uuid: nil), visibleFrame: CGRect(x: 2560, y: 0, width: 1080, height: 1920),
        range: ColumnRange(minCols: 1, maxCols: 6, defaultCols: 3, maxRows: 2, isPortrait: true),
        profile: DisplayProfile(columns: 3, gap: 8, padding: 8))

    init(_ settings: TesseraSettings = .defaults, granted: Bool = true, unfinished: Int? = nil, on display: DisplayContext = MenuFixture.display) {
        let model = SettingsModel(settings: settings)
        self.model = model
        model.setTilingPaused = { model.isTilingPaused = $0 }
        let window = WindowRef(element: AXUIElementCreateApplication(0), pid: 0, windowID: 7, bundleID: "com.apple.Safari")
        let frame = CGRect(x: 0, y: 0, width: 900, height: 900)
        let ticket = WindowMutationContext(topology: { WindowTopology(primary: 1, displays: []) }, workspaces: { [:] }).capture()
        menu = MenuBarMenu(model: model, source: .init(
            presenter: { nil }, run: { [weak self] in self?.ran.append($0) },
            front: { [weak self] in
                await self?.late()
                return MenuFrontContext(window: window, frame: frame, display: display, ticket: ticket)
            },
            autoTileAction: { [weak self] in
                await self?.late()
                return LastAutoTileAction(bundleID: "com.apple.Safari", appName: "Safari", undoMarker: 5)
            },
            solo: { _ in
                SoloMenuSnapshot(window: window, frame: frame, appName: "Safari", display: display, ticket: ticket, marker: 4, hasPreference: true)
            },
            canUndo: { [weak self] in await self?.late(); return true },
            canRedo: { [weak self] in await self?.late(); return self?.canRedo ?? false },
            tiled: { ("Studio Display", 3) }, displays: { [Self.display, Self.portrait] },
            frontApp: { [weak self] in self?.front }, stopTiling: { [weak self] in self?.stopped.append($0) },
            isEnteringPassword: { false }, unfinishedSetup: { unfinished }))
        menu.accessibilityGranted = granted
    }

    private func late() async {
        guard !answered else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() { menu.menuNeedsUpdate(menu.menu) }

    func answer() async {
        for _ in 0..<50 { await Task.yield() }
        answered = true
        for next in waiting { next.resume() }
        waiting = []
        try? await Task.sleep(for: .milliseconds(100))
    }

    static func every(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(every) ?? []) } }
    /// Which items there are, in what order, and which show.
    var layout: [String] { Self.every(menu.menu).map { "\(ObjectIdentifier($0).hashValue) \($0.isHidden)" } }
    var shown: [String] { menu.menu.items.filter { !$0.isHidden }.map { $0.isSeparatorItem ? "-" : $0.title } }

    func click(_ item: NSMenuItem) {
        guard item.isEnabled, let menu = item.menu else { return }
        menu.performActionForItem(at: menu.index(of: item))
    }
}

@main @MainActor
enum VerifySetupAndMenu {
    static func main() async throws {
        _ = NSApplication.shared
        let work = URL(fileURLWithPath: CommandLine.arguments[1]), output = URL(fileURLWithPath: CommandLine.arguments[2])
        let checks = Checks()
        await verifyOrder(checks)
        await verifyNothingMoves(checks)
        verifyDontTile(checks)
        verifyPause(checks)
        verifyLayouts(checks)
        try await verifyStartingSettings(checks, in: work)
        await verifySetupSnap(checks)
        verifyRegularUndoInPractice(checks)
        await verifyLogin(checks)
        try verifyFinishSetup(checks)
        try await renderEverything(checks, to: output)
        try await renderLayouts(to: output)
        checks.finish()
    }

    private static func verifyOrder(_ checks: Checks) async {
        let fixture = MenuFixture(.newInstall)
        fixture.open()
        checks.expect(fixture.shown == ["Studio Display · 3 windows tiled", "-", "Undo Last Move", "Redo Last Move", "What Just Happened?", "-",
                                        "Tile All Windows", "Restore My Desk", "Snap Front Window", "Columns", "-", "Don’t Tile Safari", "Pause Automatic Tiling",
                                        "-", "Settings…", "Quit Tessera"], "A new install’s menu has the approved items in the approved order")
        checks.expect(Array(fixture.menu.snap.submenu!.items.prefix(2)).map(\.title) == ["Remember Split", "Tile Evenly"],
                      "Remember Split and Tile Evenly come first under Snap Front Window")
        let redo = fixture.menu.redo
        checks.expect(redo.keyEquivalent.lowercased() == "z" && redo.keyEquivalentModifierMask == [.control, .option, .shift],
                      "Redo shows ⌃⌥⇧Z")
        checks.expect(fixture.menu.tileAll.keyEquivalent == "t" && fixture.menu.tileAll.keyEquivalentModifierMask == [.control, .option]
                          && fixture.menu.settings.keyEquivalent == ",", "Items show their shortcuts")

        var saved = TesseraSettings.defaults
        saved.menuBarItems.shortcuts = true
        saved.menuBarItems.checkForUpdates = true
        saved.menuBarItems.tileAll = false
        saved.menuBarItems.restoreDesk = false
        saved.menuBarItems.undo = false
        saved.menuBarItems.redo = false
        saved.menuBarItems.explain = false
        saved.hotkeysEnabled = false
        let mine = MenuFixture(saved)
        mine.open()
        checks.expect(mine.shown == ["Studio Display · 3 windows tiled", "Resume Shortcuts", "-", "Snap Front Window", "Columns", "-",
                                     "Don’t Tile Safari", "Pause Automatic Tiling", "-", "Settings…", "Shortcuts…", "Check for Updates…", "Quit Tessera"],
                      "Saved choices still decide which items show, with no stray separator")
        saved.menuBarItems.redo = true
        let redoOnly = MenuFixture(saved)
        redoOnly.open()
        checks.expect(redoOnly.shown.prefix(4) == ["Studio Display · 3 windows tiled", "Resume Shortcuts", "-", "Redo Last Move"],
                      "Undo and Redo are hidden one by one")
        let earlier = MenuFixture()
        earlier.open()
        checks.expect(Array(earlier.shown.suffix(4)) == ["Settings…", "Shortcuts…", "Check for Updates…", "Quit Tessera"],
                      "Anyone who used Tessera before keeps Shortcuts… and Check for Updates…")
        fixture.menu.updateWaiting = true
        fixture.open()
        checks.expect(Array(fixture.shown.suffix(3)) == ["Settings…", "Update Available…", "Quit Tessera"], "A waiting update shows by Settings…")

        let blocked = MenuFixture(granted: false)
        blocked.open()
        checks.expect(Array(blocked.shown.prefix(3)) == ["Accessibility not granted", "Finish Setup…", "-"] && !blocked.menu.tileAll.isEnabled,
                      "Without permission the menu says so and offers Finish Setup…")
        blocked.menu.tapFailed = true
        blocked.open()
        checks.expect(blocked.shown.first == "Tessera can’t read the trigger", "An unreadable trigger keeps its own reason")
    }

    private static func verifyNothingMoves(_ checks: Checks) async {
        for display in [MenuFixture.display, MenuFixture.portrait] {
            let fixture = MenuFixture(on: display), menu = fixture.menu!
            fixture.open()
            let before = fixture.layout
            checks.expect(!menu.undo.isEnabled && !menu.redo.isEnabled && !menu.solo.isEnabled && !menu.undoAndSkip.isEnabled
                              && menu.columns.submenu!.items.allSatisfy { !$0.isEnabled || $0.isSeparatorItem },
                          "Items that need an answer start greyed")
            await fixture.answer()
            checks.expect(fixture.layout == before, "Late answers add, remove, hide and move nothing (\(display.range.isPortrait ? "portrait" : "landscape"))")
            checks.expect(menu.undo.isEnabled && menu.redo.isEnabled && menu.solo.isEnabled && menu.solo.title == "Last Window · Safari"
                              && menu.undoAndSkip.isEnabled && menu.undoAndSkip.title == "Undo and Don’t Auto-Tile Safari",
                          "They enable and name the items they are about")
            let counts = menu.columns.submenu!.items.filter { $0.isEnabled && !$0.isSeparatorItem }.map(\.title)
            checks.expect(counts == (display.range.isPortrait
                ? ["One More Row", "One Fewer Row", "1 Row", "2 Rows", "3 Rows", "4 Rows", "5 Rows", "6 Rows"]
                : ["One More Column", "One Fewer Column", "2 Columns", "3 Columns", "4 Columns"])
                && menu.columns.submenu!.items.filter { $0.state == .on }.map(\.representedCount) == [3],
                "Only the counts the front display allows can be chosen, the current one ticked")
            if let two = menu.columns.submenu!.items.first(where: { $0.representedCount == 2 }) { fixture.click(two) }
            checks.expect(fixture.ran == [.columns(.set(2), display: .id(display.id.storageKey))],
                          "Columns changes the display it showed, whichever is in front by then")
            fixture.ran = []
            fixture.click(menu.redo)
            checks.expect(fixture.ran == [.redo], "Redo Last Move redoes")
            fixture.ran = []
            fixture.click(menu.undoAndSkip)
            checks.expect(fixture.ran == [.undoAndSkipAutoTile(bundleID: "com.apple.Safari", appName: "Safari", expectedMarker: 5)],
                          "Undo and Don’t Auto-Tile is still reachable")
            let nothing = MenuFixture(on: display)
            nothing.canRedo = false
            nothing.open()
            await nothing.answer()
            checks.expect(nothing.menu.undo.isEnabled && !nothing.menu.redo.isEnabled && nothing.layout.count == before.count,
                          "With nothing to redo, Redo Last Move stays in its place, greyed")
            // Closed before the answers arrive.
            let closed = MenuFixture(on: display)
            closed.open()
            closed.menu.menuDidClose(closed.menu.menu)
            await closed.answer()
            checks.expect(!closed.menu.solo.isEnabled && !closed.menu.undo.isEnabled && !closed.menu.redo.isEnabled,
                          "An answer for a menu that closed is dropped")
        }
    }

    private static func verifyDontTile(_ checks: Checks) {
        var settings = TesseraSettings.defaults
        settings.autoTileExcludedBundleIDs = ["other.app"]
        settings.excludedBundleIDs = ["ignored.app"]
        let fixture = MenuFixture(settings), item = fixture.menu.dontTile
        fixture.open()
        checks.expect(item.state == .off && item.isEnabled, "Don’t Tile starts unticked for an app Tessera tiles")
        // The app in front changes while the menu is open: the click still means the one named.
        fixture.front = ("com.apple.Notes", "Notes")
        fixture.click(item)
        checks.expect(fixture.model.settings.autoTileExcludedBundleIDs == ["other.app", "com.apple.Safari"] && fixture.stopped == ["com.apple.Safari"],
                      "Don’t Tile acts on the app it names and no other")
        fixture.front = ("com.apple.Safari", "Safari")
        fixture.open()
        checks.expect(item.state == .on, "It is ticked once on")
        fixture.click(item)
        checks.expect(fixture.model.settings.autoTileExcludedBundleIDs == ["other.app"], "Clicking again takes it back")
        fixture.front = ("ignored.app", "Ignored")
        fixture.open()
        checks.expect(item.state == .on && !item.isEnabled, "An app Tessera ignores completely is ticked but not changed here")
        fixture.front = nil
        fixture.open()
        checks.expect(!item.isEnabled && item.title == "Don’t Tile This App", "With no suitable app in front it is greyed")
    }

    private static func verifyPause(_ checks: Checks) {
        let fixture = MenuFixture(), item = fixture.menu.pause
        var saves = 0
        fixture.model.onChange = { _ in saves += 1 }
        fixture.open()
        fixture.click(item)
        fixture.open()
        checks.expect(fixture.model.isTilingPaused && item.state == .on && saves == 0, "Pause is ticked and never saved")
        fixture.click(item)
        fixture.open()
        checks.expect(!fixture.model.isTilingPaused && item.state == .off, "Clicking again resumes")
        let idle = MenuFixture(.newInstall)
        idle.open()
        checks.expect(!idle.menu.pause.isEnabled, "With automatic tiling off there is nothing to pause")
    }

    static func event(_ frame: CGRect, source: CommandSource = .ring) -> HelpEvent {
        HelpEvent(kind: .snapped(app: "Safari", frame: frame, neighbours: []), source: source, displayKey: "d", displayName: "Studio Display",
                  apps: ["Safari"], frames: [frame], usable: CGRect(x: 0, y: 0, width: 1000, height: 800), portrait: false,
                  key: nil, split: nil, previousSplit: nil)
    }

    private static func verifySetupSnap(_ checks: Checks) async {
        let snap = SetupSnap()
        var raised = 0, undone: [HelpEvent] = [], failure: String?
        snap.onResult = { raised += 1 }
        snap.undo = { undone.append($0); return failure }
        let left = event(CGRect(x: 0, y: 0, width: 500, height: 800))
        func record(_ event: HelpEvent, of window: Int = 1, marker: Int? = 3, moved: Bool = true, began: Date = Date()) {
            snap.record(event, of: window, receipt: MoveReceipt(moved: moved, undoMarker: marker), began: began)
        }
        record(left)
        checks.expect(snap.phase == .waiting, "A snap made on another step isn’t counted")
        snap.listeningSince = Date()
        record(left, began: Date().addingTimeInterval(-1))
        checks.expect(snap.phase == .waiting, "Nor is one that began before the move page showed")
        for source in [CommandSource.automation, .coach] { record(event(left.frames[0], source: source)) }
        checks.expect(snap.phase == .waiting && raised == 0, "Only a snap the person made counts")
        record(left, marker: nil, moved: false)
        checks.expect(snap.phase == .alreadyThere(position: "is on the left") && raised == 1 && !snap.canUndo,
                      "A window already in place is no success, and offers no undo")
        checks.expect(SetupSnap.alreadyThere("is on the left") == "Your window is already on the left. Try another direction."
                          && SetupSnap.alreadyThere("fills the screen") == "Your window already fills the screen. Try another direction.",
                      "It says where the window already is")
        raised = 0
        record(left)
        checks.expect(snap.phase == .worked(position: "is on the left") && raised == 1, "Any direction counts, and the text says where it really went")
        record(left, marker: nil, moved: false)
        checks.expect(snap.phase == .worked(position: "is on the left") && snap.canUndo, "Repeating the flick that worked keeps its Undo")
        record(event(CGRect(x: 500, y: 0, width: 500, height: 800)), marker: nil, moved: false)
        checks.expect(snap.phase == .alreadyThere(position: "is on the right") && !snap.canUndo,
                      "A window moved by hand since is described where it is now")
        record(left)
        await snap.undoMove()
        checks.expect(undone.map(\.undoMarker) == [3] && undone.first?.id == left.id && snap.phase == .undone, "Undo it asks for exactly that move")
        record(left, marker: 9)
        checks.expect(snap.phase == .undone && snap.move == nil, "Later snaps don’t restart completed practice")
        snap.reset()
        checks.expect(snap.phase == .waiting && !snap.didSnap && snap.listeningSince == nil, "Reopening practice starts a fresh lesson")
        snap.listeningSince = Date()
        record(left, marker: nil)
        await snap.undoMove()
        checks.expect(undone.count == 1 && !snap.canUndo, "A move something newer is already on top of offers no undo")
        failure = "Too late"
        record(left, marker: 4)
        await snap.undoMove()
        checks.expect(snap.phase == .undoFailed("Too late"), "An undo that failed says so")
        record(left)
        record(event(CGRect(x: 500, y: 0, width: 500, height: 800)), of: 2, marker: nil, moved: false)
        checks.expect(snap.phase == .alreadyThere(position: "is on the right") && !snap.canUndo && snap.move == nil,
                      "Another window that was already in place replaces the earlier success and its Undo")
    }
}

private extension NSMenuItem {
    var representedCount: Int? {
        if case let .columns(.set(count), _)? = (representedObject as? CommandBox)?.command { count } else { nil }
    }
}
