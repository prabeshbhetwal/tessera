import AppKit
import os
import TesseraCore

/// The file behind Restore My Desk: who may read it, the order of its reads and writes, and forgetting it (PRO-203).
@MainActor
enum VerifyDeskFile {
    private typealias Desk = VerifyDeskRecorder.Desk
    private static let files = FileManager.default

    static func run() async throws {
        let checks = CheckList()
        try await staysPrivate(checks)
        try await keepsItsOrderOffTheMainThread(checks)
        try await forgettingCanFail(checks)
        try await damagedFileCanBeForgotten(checks)
        await forgettingDuringALook(checks)
        await forgettingStartsAgain(checks)
        try await aFailedSaveIsTriedLater(checks)
        try await findsATwinDisplayAlone(checks)
        try checks.finish()
    }

    private static func newURL() throws -> URL {
        let folder = files.temporaryDirectory.appending(path: "tessera-verify-desk-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "desks.json")
    }

    private static func mode(_ url: URL) -> Int? { (try? files.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int }

    private static func staysPrivate(_ checks: CheckList) async throws {
        let url = try newURL(), file = DeskFile(url)
        try Data("{}".utf8).write(to: url)
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        let read = await file.load()
        checks.expect(read.data == Data("{}".utf8) && mode(url) == 0o600, "A file others could read is made private again on load")
        try await file.save(Data("new".utf8))
        let names = try files.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        checks.expect(mode(url) == 0o600 && names == ["desks.json"], "Saving leaves one private file and no copies")
    }

    private static func keepsItsOrderOffTheMainThread(_ checks: CheckList) async throws {
        let url = try newURL(), file = DeskFile(url)
        // Started from the main actor, as the recorder does. `async let` could start them in either order.
        let first = Task { try await file.save(Data("first".utf8)) }
        let second = Task { try await file.save(Data("second".utf8)) }
        try await first.value
        try await second.value
        checks.expect(try Data(contentsOf: url) == Data("second".utf8), "Writes keep their order")
        let third = Task { try await file.save(Data("third".utf8)) }
        let gone = Task { try await file.remove() }
        try await third.value
        try await gone.value
        checks.expect(!files.fileExists(atPath: url.path), "Forgetting right after a save wins")

        // A held queue stands for a disk that has stopped answering.
        let queue = DispatchQueue(label: "held"), slow = DeskFile(try newURL(), queue: queue)
        queue.suspend()
        var asked = false
        let saving = Task {
            asked = true
            try await slow.save(Data("late".utf8))
        }
        while !asked { await Task.yield() }
        let early = files.fileExists(atPath: slow.url.path)
        queue.resume()
        try await saving.value
        checks.expect(!early && files.fileExists(atPath: slow.url.path), "File work waits its turn off the main thread")
    }

    private static func forgettingCanFail(_ checks: CheckList) async throws {
        let desk = Desk(ExecutorFixture(VerifyLayouts.scrambled())), model = desk.fixture.model
        defer { desk.stop() }
        await desk.settle()
        let folder = desk.file.deletingLastPathComponent().path, before = desk.history
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        let again = Task { @MainActor in await model.forgetDesks?() }
        let problem = await model.forgetDesks?(), second = await again.value
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        checks.expect(problem != nil && second == problem, "Asking again while it is being deleted waits for the same answer")
        checks.expect(problem?.hasPrefix("Tessera couldn’t delete") == true && desk.history == before && model.hasDeskFile,
                      "When the file can’t be deleted, it says so and Forget stays available: \(problem ?? "nothing")")
        await desk.settle()
        checks.expect(await model.forgetDesks?() == nil && !model.hasDeskFile, "Trying again works once the disk allows it")
    }

    private static func damagedFileCanBeForgotten(_ checks: CheckList) async throws {
        let url = try newURL()
        try Data("not a desk".utf8).write(to: url)
        let desk = Desk(ExecutorFixture(VerifyLayouts.scrambled()), file: url, busy: true), model = desk.fixture.model
        defer { desk.stop() }
        await desk.load()
        checks.expect(desk.history.isEmpty && model.hasDeskFile, "A file that can’t be read can still be forgotten")
        _ = await model.forgetDesks?()
        checks.expect(!files.fileExists(atPath: url.path) && !model.hasDeskFile, "And then it is gone")
    }

    /// The next look or quitting writes it, whichever comes first. Nothing else tries in between.
    private static func aFailedSaveIsTriedLater(_ checks: CheckList) async throws {
        for quits in [false, true] {
            let url = try newURL(), folder = url.deletingLastPathComponent().path
            try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
            let desk = Desk(ExecutorFixture(VerifyLayouts.scrambled()), file: url)
            await desk.settle()
            let waits = desk.waits
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
            for _ in 0..<20 { await Task.yield() }
            checks.expect(desk.history.count == 1 && !files.fileExists(atPath: url.path) && desk.waits == waits && desk.recorder.isIdle,
                          "A save that fails isn’t tried over and over")
            if !quits {
                desk.recorder.activity()
                await desk.settle()
            }
            // Read before stopping, which writes too.
            let looked = try? Data(contentsOf: url)
            desk.stop()
            let saved = (quits ? try? Data(contentsOf: url) : looked).flatMap { DeskMemory.decode($0, session: "this start") }
            checks.expect(saved?.desks == desk.history, quits ? "Quitting writes what a failed save left behind" : "So does the next look")
        }
    }

    /// What it knew about the windows goes too, so they have to settle all over again.
    private static func forgettingStartsAgain(_ checks: CheckList) async {
        let desk = Desk(ExecutorFixture(VerifyLayouts.scrambled()))
        defer { desk.stop() }
        await desk.settle()
        let forgotten = desk.now, problem = await desk.fixture.model.forgetDesks?()
        await desk.settle()
        let waited = desk.remembered.map { $0.updated.timeIntervalSince(forgotten) } ?? 0
        checks.expect(problem == nil && waited >= DeskTracker.settleTime, "After forgetting, windows settle again before they are remembered: \(waited) s")
    }

    /// A desk saved beside an identical display, and Tessera started again with only one of them connected.
    private static func findsATwinDisplayAlone(_ checks: CheckList) async throws {
        // The families Tessera knows last as long as the process, so no other check may use this display.
        let raw = DisplayID(vendor: 203, model: 2031, serial: 7, uuid: "twin-a"), saved = "203-2031-7|uuid:twin-a"
        let url = try newURL(), model = SettingsModel(), window = ExecutorFixture.rect(0, 900)
        let displays = DisplayService(settings: { model.settings }, snapshotProvider: {
            [DisplayContext(id: WindowTopology.identified([7: raw]).identities[7]!, visibleFrame: ClosePriorityFixture.usable,
                            range: ColumnRange(minCols: 2, maxCols: 6, defaultCols: 6, maxRows: 2, isPortrait: false),
                            profile: DisplayProfile(columns: 6))]
        })
        checks.expect(displays.displays.map(\.id.storageKey) == ["203-2031-7"], "The check starts with a twin Tessera hasn’t heard of")
        let twin = DisplayContext(id: DisplayID(vendor: 203, model: 2031, serial: 7, uuid: "twin-a", disambiguator: "uuid:twin-a"),
                                  visibleFrame: displays.displays[0].visibleFrame, range: displays.displays[0].range,
                                  profile: displays.displays[0].profile)
        let place = WindowPlace(bundleID: VerifyLayouts.editor, frame: window, on: twin)!
        let memory = DeskMemory(session: "s", desks: [SavedDesk(displays: [saved], windows: [.init(place: place, identity: nil)],
                                                                updated: Date(timeIntervalSinceReferenceDate: 900_000))])
        try JSONEncoder().encode(memory).write(to: url)
        var changes: [String] = []
        displays.onWillChange = { changes.append("will") }
        displays.onChange = { changes.append("did") }
        displays.onScreenParametersChange = { changes.append("contexts") }
        let recorder = DeskRecorder(model: model, displays: displays, windows: WindowService(), file: url, session: "s",
                                    surroundings: .init(isAway: { true }, isBusy: { true }, listens: false))
        defer { recorder.stop() }
        await recorder.loading?.value
        checks.expect(model.deskMemory.history(for: DeskMemory.key(for: displays.displays)).count == 1,
                      "A desk saved beside an identical display is found again when only one is connected at launch")
        checks.expect(changes == ["will", "did", "contexts"], "Moves under way and automatic tiling hear about the new key")
    }

    private static func forgettingDuringALook(_ checks: CheckList) async {
        let windows = VerifyLayouts.scrambled(), gate = Gate()
        let desk = Desk(ExecutorFixture(windows, visible: { _, _, _, retaining in gate.pass(); return windows.visible(retaining: retaining) }))
        defer { desk.stop() }
        await desk.settle()
        _ = await desk.fixture.snap(1, to: ExecutorFixture.rect(0, 1000))
        gate.arm()
        desk.recorder.activity()
        await gate.waitUntilHolding()
        desk.frozen.withLock { $0 = true }
        let problem = await desk.fixture.model.forgetDesks?()
        gate.release()
        try? await Task.sleep(for: .milliseconds(300))
        checks.expect(problem == nil && desk.history.isEmpty && !FileManager.default.fileExists(atPath: desk.file.path), "A look under way doesn’t bring back what was forgotten")
    }
}
