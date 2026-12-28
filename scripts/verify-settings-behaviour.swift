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
    try verifyTipInterruptions()
    try verifyTriggerAccess(in: output)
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
    navigation.query = "gap"
    navigation.resultsOpen = true
    _ = try fixture.window.bitmap()
    guard let entry = SettingsSearch.results(for: "filter excluded apps never auto-tile").first(where: { $0.pane == "excludedApps" })
            ?? SettingsCatalog.entries.first(where: { $0.id == "excludedApps/Never auto-tile" })
    else { throw FixtureFailure(detail: "No result to choose") }
    navigation.reveal(entry)
    navigation.closeResults()
    fixture.window.makeFirstResponder(nil)
    _ = try fixture.window.bitmap(after: 1.2)
    let responder = fixture.window.firstResponder
    try require(responder != nil && responder !== fixture.window, "Choosing a result left the keyboard nowhere")
    navigation.clearSearch()
    try require(navigation.query.isEmpty && !navigation.resultsOpen && !navigation.showsResults,
                "Settings kept its last search after closing")
}

@MainActor
private func verifyTipInterruptions() throws {
    let workspace = NotificationCenter(), app = NotificationCenter()
    let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
    var screens = [display, CGRect(x: 1512, y: 0, width: 1920, height: 1080)]
    var count = 0
    let interruptions = HelpInterruptions(workspace: workspace, app: app, screens: { screens }, onInterrupt: { count += 1 })
    let events = [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.willSleepNotification,
                  NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification]
    for event in events { workspace.post(name: event, object: nil) }
    try require(count == 0, "An interruption was reported with no tip showing")
    interruptions.displayFrame = display
    for event in events { workspace.post(name: event, object: nil) }
    try require(count == events.count, "A Space switch or sleep left the tip up: \(count)")
    screens.removeLast()
    app.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    try require(count == events.count, "Unplugging another display closed the tip")
    screens = []
    app.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    try require(count == events.count + 1, "Unplugging the tip's display left the tip up")
}

/// Setup only moves on, and General only stops warning, once the trigger itself works.
@MainActor
private func verifyTriggerAccess(in output: URL) throws {
    let access = TriggerAccess.shared
    let original = access.state
    defer { access.state = original; OnboardingView.saveStep(nil) }
    access.state = .missing
    let setup = FixtureWindow.holding(OnboardingView(startStep: OnboardingView.accessibilityStep) {},
                                      size: CGSize(width: 600, height: 500), appearance: .aqua)
    defer { setup.close() }
    _ = try setup.bitmap()
    access.state = .broken
    try writeBitmap(try setup.bitmap(), named: "setup-trigger-broken", in: output)
    try require(OnboardingView.savedStep == OnboardingView.accessibilityStep, "Setup moved on with a dead trigger")
    access.state = .working
    _ = try setup.bitmap()
    try require(OnboardingView.savedStep == OnboardingView.accessibilityStep + 1, "Setup did not move on once the trigger worked")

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
