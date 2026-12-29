import AppKit
import SwiftUI
import TesseraCore

/// Settings, search, setup and tip behaviour that must hold whatever the system does around the window.
/// No window is ordered on screen, and no permission is asked for or changed.
@MainActor
func verifySettingsBehaviour(in output: URL) throws {
    try verifyChosenAppIsAdded()
    try verifySettingsStepsAside()
    try verifyRecorderStopsOnClick()
    try verifySearchEnds()
    try verifyRevealedRowFocus()
    try verifyTipInterruptions()
    try verifyTriggerAccess(in: output)
    try verifyRepairLeavesAWorkingTriggerAlone()
    print("PASS app picker, window level, recorder clicks, search focus, tip interruptions and trigger access checks")
}

/// SwiftUI clears `isPresented` before it hands over the chosen file; the app must still reach its list.
@MainActor
private func verifyChosenAppIsAdded() throws {
    let app = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
    for list in [ExcludedAppPicker.ListKind.autoTile, .full] {
        var settings = TesseraSettings.defaults
        settings.autoTileExcludedBundleIDs = []
        settings.excludedBundleIDs = []
        var picker = ExcludedAppPicker()
        picker.choose(for: list)
        try require(picker.isPresented, "Choose App… did not open the picker")
        picker.isPresented = false
        picker.finish(.success(app), settings: &settings)
        picker.finish(.success(app), settings: &settings)
        try require(settings.autoTileExcludedBundleIDs == (list == .autoTile ? ["com.apple.finder"] : [])
                    && settings.excludedBundleIDs == (list == .full ? ["com.apple.finder"] : []),
                    "A chosen app did not reach the \(list) list exactly once")
    }
}

@MainActor
private func verifySettingsStepsAside() throws {
    var level = SettingsWindowLevel()
    try require(level.level(keepsOnTop: true) == .floating && level.level(keepsOnTop: false) == .normal,
                "Keep Settings on top no longer sets the level")
    level.systemPromptWillOpen()
    try require(level.level(keepsOnTop: true) == .normal, "Settings floated over a prompt Tessera opened")
    level.activated("com.apple.systempreferences")
    try require(level.level(keepsOnTop: true) == .normal, "Settings floated over System Settings")
    level.activated("com.apple.TextEdit")
    try require(level.level(keepsOnTop: true) == .floating, "Settings stayed down over an ordinary app")
    level.activated("com.apple.UserNotificationCenter")
    try require(level.level(keepsOnTop: true) == .normal, "Settings floated over a permission prompt")
    level.settingsBecameKey()
    try require(level.level(keepsOnTop: true) == .floating, "Going back to Settings did not restore its level")

    // Nothing ever comes forward: the prompt never appears, or it goes again without a change of app.
    let asked = Date()
    level.systemPromptWillOpen(now: asked)
    level.looked(promptOnScreen: false, now: asked.addingTimeInterval(SettingsWindowLevel.patience - 1))
    try require(level.yielding, "Settings gave up on a prompt that may still be opening")
    level.looked(promptOnScreen: false, now: asked.addingTimeInterval(SettingsWindowLevel.patience))
    try require(!level.yielding && !level.isWaiting, "A prompt that never appeared kept Settings down")
    level.systemPromptWillOpen(now: asked)
    level.looked(promptOnScreen: true, now: asked.addingTimeInterval(60))
    try require(level.yielding, "Settings floated over a prompt still on screen")
    level.looked(promptOnScreen: false, now: asked.addingTimeInterval(61))
    try require(!level.yielding, "Settings stayed down after the prompt went")
    // A prompt that came forward by itself can also go without a change of app. System Settings is an app, so it can't.
    level.activated("com.apple.UserNotificationCenter", now: asked)
    level.looked(promptOnScreen: true, now: asked.addingTimeInterval(60))
    try require(level.yielding, "Settings floated over a prompt that came forward")
    level.looked(promptOnScreen: false, now: asked.addingTimeInterval(61))
    try require(!level.yielding, "Settings stayed down after a prompt that came forward went")
    level.activated("com.apple.systempreferences", now: asked)
    level.looked(promptOnScreen: false, now: asked.addingTimeInterval(60))
    try require(level.yielding, "Settings floated over System Settings after a while")

    let presenter = WindowPresenter(model: SettingsModel())
    var onScreen = true
    var looks = 0
    presenter.isPromptOnScreen = { looks += 1; return onScreen }
    NotificationCenter.default.post(name: Permissions.willOpenSystemPrompt, object: nil)
    try require(presenter.settingsLevel.yielding, "Settings did not step aside for a prompt")
    try spin("The window never looked for the prompt") { looks > 0 }
    onScreen = false
    try spin("Settings never went back up") { !presenter.settingsLevel.yielding }

    (onScreen, looks) = (true, 0)
    presenter.activated("com.apple.UserNotificationCenter")
    try spin("The window never looked for the prompt that came forward") { looks > 0 }
    try require(presenter.settingsLevel.yielding, "Settings did not stay aside for a prompt that came forward")
    onScreen = false
    try spin("Settings never went back up after a prompt that came forward") { !presenter.settingsLevel.yielding }
}

/// Runs the main run loop until `done`, so a slow machine only takes longer.
@MainActor
private func spin(_ failure: String, until done: () -> Bool) throws {
    let deadline = Date().addingTimeInterval(20)
    while !done(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    try require(done(), failure)
}

@MainActor
private func verifyRecorderStopsOnClick() throws {
    var states: [Bool] = []
    let observer = NotificationCenter.default.addObserver(forName: .tesseraRecorderActive, object: nil, queue: nil) { note in
        let active = note.userInfo?["active"] as? Bool
        MainActor.assumeIsolated { if let active { states.append(active) } }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    let hotkey = HotkeyRecorder(title: "Fixture", hotkey: .constant(.none), requestFocus: true)
    let window = FixtureWindow.holding(hotkey.padding(40), size: CGSize(width: 300, height: 120))
    defer { window.close() }
    _ = try window.bitmap()
    guard let space = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, characters: " ",
                                       charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49),
          let click = NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 5, y: 5), modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    else { throw FixtureFailure(detail: "Could not make recorder events") }
    // Holds whether or not macOS's Keyboard navigation is on; a fresh Mac, and the CI runner, has it off.
    try require(window.firstResponder !== window, "A new shortcut's recorder did not take the keyboard")
    window.sendEvent(space)
    _ = try window.bitmap()
    try require(states == [true], "Space did not start the recorder: \(states)")
    NSApp.sendEvent(click)
    _ = try window.bitmap()
    try require(states == [true, false], "Clicking elsewhere left the recorder capturing: \(states)")
}

/// A closed window forgets its search, and a chosen result's row takes the keyboard.
@MainActor
private func verifySearchEnds() throws {
    let fixture = SettingsFixture(.general, appearance: .aqua)
    defer { fixture.window.close() }
    let navigation = fixture.navigation
    // Whichever way this Mac's Keyboard navigation is set; `verifyRevealedRowFocus` covers a row whose controls can't have it.
    for id in ["ring/Chord", "excludedApps/Never auto-tile"] {
        navigation.query = "gap"
        navigation.resultsOpen = true
        _ = try fixture.window.bitmap()
        guard let entry = SettingsCatalog.entries.first(where: { $0.id == id }) else { throw FixtureFailure(detail: "No result \(id)") }
        navigation.reveal(entry)
        navigation.closeResults()
        fixture.window.makeFirstResponder(nil)
        _ = try fixture.window.bitmap(after: 1.2)
        let responder = fixture.window.firstResponder
        try require(responder != nil && responder !== fixture.window,
                    "Choosing \(id) left the keyboard nowhere with Keyboard navigation \(NSApp.isFullKeyboardAccessEnabled ? "on" : "off")")
        try require(navigation.highlight != nil && navigation.focusRequest != nil, "The highlight for \(id) cleared too early to check")
    }
    navigation.clearSearch()
    try require(navigation.highlight == nil && navigation.focusRequest == nil,
                "Settings would reopen at the last result")
    try require(navigation.query.isEmpty && !navigation.resultsOpen && !navigation.showsResults,
                "Settings kept its last search after closing")
}

/// macOS gives switches and buttons the keyboard only while Keyboard navigation is on, and SwiftUI offers no way to set that
/// for one process. Text stands for a row whose controls can't have the keyboard, and a text field for one whose can.
@MainActor
private func verifyRevealedRowFocus() throws {
    guard let entry = SettingsCatalog.entries.first(where: { $0.id == "excludedApps/Never auto-tile" })
    else { throw FixtureFailure(detail: "No Never auto-tile result") }
    for takesKeyboard in [false, true] {
        let navigation = SettingsNavigation()
        navigation.reveal(entry)
        let row = Group { if takesKeyboard { TextField("Fixture", text: .constant("")) } else { Text("Fixture") } }
            .settingAnchor(entry.anchor)
            .environment(\.settingsPaneKey, "excludedApps")
            .environment(\.settingsHighlight, navigation.highlight)
            .environment(\.settingsInspector, navigation)
        let window = FixtureWindow.holding(row.padding(40), size: CGSize(width: 300, height: 120))
        defer { window.close() }
        window.makeFirstResponder(nil)
        _ = try window.bitmap(after: 1.2)
        try require(window.firstResponder !== window, "A revealed row left the keyboard nowhere")
        let named = (window.firstResponder as? NSView)?.accessibilityLabel() == entry.title
        try require(named != takesKeyboard, takesKeyboard ? "A revealed row took the keyboard from its own text field"
                                                          : "VoiceOver can't tell which row was revealed")
    }
}

@MainActor
private final class ConnectedScreens {
    var frames: [CGDirectDisplayID: CGRect]
    init(_ frames: [CGDirectDisplayID: CGRect]) { self.frames = frames }
}

@MainActor
private func verifyTipInterruptions() throws {
    let workspace = NotificationCenter(), app = NotificationCenter()
    let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let beside = CGRect(x: 1512, y: 0, width: 1512, height: 982)
    let connected = ConnectedScreens([1: display, 2: beside])
    var count = 0
    let interruptions = HelpInterruptions(workspace: workspace, app: app, screens: { connected.frames }, onInterrupt: { count += 1 })
    let events = [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.willSleepNotification,
                  NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification]
    for event in events { workspace.post(name: event, object: nil) }
    try require(count == 0, "An interruption was reported with no tip showing")
    interruptions.displayFrame = display
    for event in events { workspace.post(name: event, object: nil) }
    try require(count == events.count, "A Space switch or sleep left the tip up: \(count)")
    connected.frames[2] = nil
    app.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    try require(count == events.count, "Unplugging another display closed the tip")
    // A display of the same size moves into the unplugged one's place.
    connected.frames = [2: display]
    app.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    try require(count == events.count + 1, "Another display took the tip's place and the tip stayed up")
    connected.frames = [:]
    app.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    try require(count == events.count + 2, "Unplugging the tip's display left the tip up")
}

/// The trigger can recover while Fix Permission is on offer; pressing it must not reset the permission then.
@MainActor
private func verifyRepairLeavesAWorkingTriggerAlone() throws {
    var resets = 0
    // A refused reset, so the check never reaches the real permission prompt.
    let access = TriggerAccess(state: .broken) { await MainActor.run { resets += 1 }; return 1 }
    var recovers = true
    access.recheck = { if recovers { access.state = .working } }
    var answers: [Bool] = []
    Task { @MainActor in answers.append(await access.repair()) }
    try spin("Fix Permission never finished") { answers.count == 1 }
    try require(resets == 0 && answers == [true] && !access.repairFailed, "Fix Permission reset access that works again")
    recovers = false
    access.state = .broken
    Task { @MainActor in answers.append(await access.repair()) }
    try spin("Fix Permission never finished") { answers.count == 2 }
    try require(resets == 1 && answers == [true, false] && access.repairFailed, "Fix Permission skipped a dead trigger")
}

/// Setup only moves on, and General only stops warning, once the trigger itself works.
@MainActor
private func verifyTriggerAccess(in output: URL) throws {
    let access = TriggerAccess.shared
    let original = access.state
    defer { access.state = original; SetupProgress().windowClosed() }
    access.state = .missing
    let setup = FixtureWindow.holding(OnboardingView(startStep: OnboardingView.accessibilityStep) {},
                                      size: CGSize(width: 600, height: 500), appearance: .aqua)
    defer { setup.close() }
    _ = try setup.bitmap()
    access.state = .broken
    try writeBitmap(try setup.bitmap(), named: "setup-trigger-broken", in: output)
    try require(SetupProgress().openStep == OnboardingView.accessibilityStep, "Setup moved on with a dead trigger")
    access.state = .working
    _ = try setup.bitmap()
    try require(SetupProgress().openStep == OnboardingView.accessibilityStep + 1, "Setup did not move on once the trigger worked")

    let general = SettingsFixture(.general, appearance: .aqua)
    defer { general.window.close() }
    let working = try general.capture("general-trigger-working", in: output)
    access.state = .broken
    let broken = try general.capture("general-trigger-broken", in: output)
    try verifyPixelChange(from: working, to: broken, horizontalRegion: 0.2..<0.65, description: "a trigger that stopped working")
    access.state = .missing
    let missing = try general.capture("general-access-missing", in: output)
    try verifyPixelChange(from: broken, to: missing, horizontalRegion: 0.2..<0.65, description: "Accessibility being revoked")
}
