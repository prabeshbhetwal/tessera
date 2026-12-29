import CoreGraphics
import Foundation
import Testing
@testable import TesseraCore

struct SetupChoiceTests {
    @Test func newInstallWaitsToBeAsked() {
        let s = TesseraSettings.newInstall
        #expect(s.tidyChoice == .onlyWhenAsked)
        #expect(!s.splitTilesNewWindow && !s.splitFillsClosedGap)
        #expect(s.splitRebalancesOnSnap && s.learnSplits, "snaps the person makes still balance neighbours")
        #expect(TesseraSettings.defaults.tidyChoice == .automatic, "Restore Defaults and older files keep what they had")
    }

    @Test func confirmingTheCurrentChoiceWritesNothing() {
        var off = TesseraSettings.defaults
        off.learnSplits = false
        #expect(off.tidyChoice == .onlyWhenAsked, "neither behaviour runs without learning")
        let before = off
        off.choose(.onlyWhenAsked)
        #expect(off == before)
    }

    @Test func eachChoiceSetsBothBehaviours() {
        var s = TesseraSettings.defaults
        s.learnSplits = false
        s.choose(.automatic)
        #expect(s.tidyChoice == .automatic && s.learnSplits)
        s.choose(.onlyWhenAsked)
        #expect(s.tidyChoice == .onlyWhenAsked && s.learnSplits)
    }

    @Test func aMixMatchesNeitherChoice() {
        var s = TesseraSettings.defaults
        s.splitFillsClosedGap = false
        #expect(s.tidyChoice == nil)
        s.splitFillsClosedGap = true
        s.splitTilesNewWindow = false
        #expect(s.tidyChoice == nil)
    }

    /// Only a Mac without a settings file is new; a file, even a damaged one, is somebody's.
    @Test func onlyAMissingFileIsNew() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = folder.appendingPathComponent("settings.json")
        let none = await SettingsStore(fileURL: file).load()
        #expect(none.foundNoFile && none.isFallback)
        var mine = TesseraSettings.defaults
        mine.splitFillsClosedGap = false
        try await SettingsStore(fileURL: file).save(mine)
        let loaded = await SettingsStore(fileURL: file).load()
        #expect(!loaded.foundNoFile && !loaded.isFallback && loaded.settings == mine)
        try Data("not json".utf8).write(to: file)
        let damaged = await SettingsStore(fileURL: file).load()
        #expect(!damaged.foundNoFile && damaged.isFallback)
    }

    /// Only a new install starts without Shortcuts… and Check for Updates…. Anyone else keeps both, unless they hid them.
    @Test func onlyNewInstallsStartWithTheShortMenu() async throws {
        let fresh = TesseraSettings.newInstall.menuBarItems
        #expect(!fresh.shortcuts && !fresh.checkForUpdates)
        #expect(fresh.tileAll && fresh.dontTile && fresh.pauseTiling)
        var old = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(TesseraSettings.newInstall)) as? [String: Any])
        for items in [nil, [:], ["undo": false], ["shortcuts": "nonsense", "checkForUpdates": 7]] as [[String: Any]?] {
            old["menuBarItems"] = items
            let kept = try SettingsStore.decode(JSONSerialization.data(withJSONObject: old)).settings.menuBarItems
            #expect(kept.shortcuts && kept.checkForUpdates && kept.undo == (items?["undo"] == nil))
        }
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let none = await SettingsStore(fileURL: missing.appendingPathComponent("settings.json")).load().settings.menuBarItems
        #expect(none.shortcuts && none.checkForUpdates)
    }

    @Test func savedMenuChoicesAreKept() throws {
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(TesseraSettings.defaults)) as? [String: Any])
        // What every earlier Tessera wrote.
        object["menuBarItems"] = ["statusLine": true, "snapSubmenu": true, "columnsSubmenu": false, "shortcuts": true,
                                  "undo": true, "checkForUpdates": true, "explain": true, "shortcutKeys": true]
        let items = try SettingsStore.decode(JSONSerialization.data(withJSONObject: object)).settings.menuBarItems
        #expect(items.shortcuts && items.checkForUpdates && !items.columnsSubmenu)
        object["menuBarItems"] = ["shortcuts": false, "checkForUpdates": false]
        let hidden = try SettingsStore.decode(JSONSerialization.data(withJSONObject: object)).settings.menuBarItems
        #expect(!hidden.shortcuts && !hidden.checkForUpdates)
        #expect(items.tileAll && items.dontTile && items.pauseTiling)
    }

    @Test(arguments: [
        (CGRect(x: 0, y: 0, width: 500, height: 800), "is on the left"),
        (CGRect(x: 505, y: 0, width: 495, height: 790), "is on the right"),
        (CGRect(x: 0, y: 0, width: 1000, height: 800), "fills the screen"),
        (CGRect(x: 0, y: 400, width: 1000, height: 400), "is at the top"),
        (CGRect(x: 0, y: 0, width: 1000, height: 400), "is at the bottom"),
        (CGRect(x: 500, y: 400, width: 500, height: 400), "is in the top right corner"),
        (CGRect(x: 0, y: 0, width: 500, height: 400), "is in the bottom left corner"),
        (CGRect(x: 333, y: 0, width: 333, height: 800), "is in the middle"),
        (CGRect(x: 300, y: 200, width: 400, height: 400), "is in the middle"),
        // Second and third of five columns, and the second of four rows.
        (CGRect(x: 200, y: 0, width: 200, height: 800), "is in place"),
        (CGRect(x: 400, y: 0, width: 200, height: 800), "is in the middle"),
        (CGRect(x: 0, y: 400, width: 1000, height: 200), "is in place"),
        (CGRect(x: 120, y: 90, width: 400, height: 400), "is in place"),
        (CGRect(x: 600, y: 200, width: 400, height: 600), "is in the top right corner"),
    ])
    func positionsAreNamedFromTheLandedFrame(frame: CGRect, phrase: String) {
        #expect(SnapPosition.phrase(for: frame.offsetBy(dx: -1200, dy: 30),
                                    in: CGRect(x: -1200, y: 30, width: 1000, height: 800)) == phrase)
    }
}
