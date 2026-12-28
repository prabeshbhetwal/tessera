import AppKit
import os
import TesseraCore

/// In-memory frames and display/Space samples for the production window actor. No desktop writes.
private final class DisplayPlacementFixture: Sendable {
    struct State {
        var topology: WindowTopology
        var spaces: [String: UInt64]
        var frames: [CGWindowID: CGRect]
        var writes: [CGWindowID: Int] = [:]
        var refusesPosition: CGWindowID?
    }

    let state: OSAllocatedUnfairLock<State>

    init(topology: WindowTopology, frames: [CGWindowID: CGRect]) {
        let spaces = Dictionary(uniqueKeysWithValues: topology.keys.map { ($0, UInt64(1)) })
        state = OSAllocatedUnfairLock(initialState: State(topology: topology, spaces: spaces, frames: frames))
    }

    func read(_ ref: WindowRef) -> CGRect? {
        guard let id = ref.windowID else { return nil }
        return state.withLock { $0.frames[id] }
    }

    func write(_ goal: CGRect, _ ref: WindowRef, _ crossing: Bool) -> Bool {
        guard let id = ref.windowID else { return false }
        return state.withLock { state in
            guard let before = state.frames[id] else { return false }
            state.writes[id, default: 0] += 1
            state.frames[id] = state.refusesPosition == id ? CGRect(origin: before.origin, size: goal.size) : goal
            return true
        }
    }

    func makeService() -> WindowService {
        let context = WindowMutationContext(topology: { self.state.withLock { $0.topology } },
                                            workspaces: { self.state.withLock { $0.spaces } })
        return WindowService(readFrame: read, writeFrame: write, mutationContext: context, fullscreen: { _ in false })
    }
}

enum DisplayPlacementChecks {
    @MainActor static func verify() async throws {
        checkIdentities()
        checkDisplayRefresh()
        checkScreensReplaced()
        try await checkCrossing()
        await checkPartialUndo()
        await checkRecovery()
    }

    private static var left: WindowTopology.Display {
        .init(number: 1, key: "left", bounds: CGRect(x: 0, y: 0, width: 1_000, height: 800), uuid: "left-uuid")
    }

    private static var right: WindowTopology.Display {
        .init(number: 2, key: "right", bounds: CGRect(x: 1_000, y: 0, width: 800, height: 800), uuid: "right-uuid")
    }

    private static func ref(_ id: CGWindowID) -> WindowRef {
        let pid = ProcessInfo.processInfo.processIdentifier
        return WindowRef(element: AXUIElementCreateApplication(pid), pid: pid, windowID: id, bundleID: "fixture.display-placement")
    }

    private static func appKit(_ frame: CGRect) -> CGRect {
        CoordinateSpace.fromAX(frame, primaryHeight: 800)
    }

    private static func checkIdentities() {
        let a = DisplayID(vendor: 4, model: 12, serial: 8, uuid: "a")
        let b = DisplayID(vendor: 4, model: 12, serial: 8, uuid: "b")
        precondition(WindowTopology.disambiguated([7: a])[7]?.storageKey == "4-12-8")
        let together = WindowTopology.disambiguated([7: a, 9: b])
        precondition(together[7]?.storageKey == "4-12-8|uuid:a" && together[9]?.storageKey == "4-12-8|uuid:b")
        let swappedNumbers = WindowTopology.disambiguated([9: a, 7: b])
        precondition(swappedNumbers[9] == together[7] && swappedNumbers[7] == together[9])

        let selectedKey = "4-12-8|uuid:a"
        let profiles = ["4-12-8": DisplayProfile(columns: 2), selectedKey: DisplayProfile(columns: 4)]
        let learned = LearnedSplit(key: SplitKey(display: selectedKey, bundleIDs: ["editor", "terminal"]),
                                   slots: [], updated: .distantPast)
        let known = WindowTopology.knownFamilies(from: Array(profiles.keys) + [learned.key.display])
        let aloneA = WindowTopology.disambiguated([7: a], knownFamilies: known)[7]!
        let aloneB = WindowTopology.disambiguated([9: b], knownFamilies: known)[9]!
        precondition(aloneA.storageKey == selectedKey && aloneA.storedProfile(in: profiles)?.columns == 4)
        precondition(aloneB.storageKey == "4-12-8|uuid:b" && aloneB.storedProfile(in: profiles) == nil)
        precondition(SplitMemory.lookup(SplitKey(display: aloneA.storageKey, bundleIDs: ["terminal", "editor"]),
                                        in: [learned]) == learned)
        precondition(SplitMemory.lookup(SplitKey(display: aloneB.storageKey, bundleIDs: ["terminal", "editor"]),
                                        in: [learned]) == nil)
        let target = DisplayContext(id: aloneA, visibleFrame: Self.left.bounds,
                                    range: SizingRule.range(for: Self.left.bounds.size, constants: .default),
                                    profile: DisplayProfile(columns: 4))
        precondition(DisplayResolver.resolve(.id(selectedKey), displays: [target], windowFrame: nil, cursor: .zero) == target)

        let unknown = DisplayID(vendor: 4, model: 12, serial: 8, uuid: nil)
        let ambiguous = WindowTopology.disambiguated([7: unknown, 9: unknown])
        precondition(ambiguous[7]?.storageKey != ambiguous[9]?.storageKey &&
                     ambiguous[7]?.hasTransientStorageKey == true && ambiguous[9]?.hasTransientStorageKey == true)
        let temporary = ambiguous[7]!
        let staleSplit = LearnedSplit(key: SplitKey(display: temporary.storageKey, bundleIDs: ["editor", "terminal"]),
                                      slots: [], updated: .distantPast)
        precondition(temporary.storedProfile(in: [temporary.storageKey: DisplayProfile(columns: 8)]) == nil)
        precondition(SplitMemory.lookup(staleSplit.key, in: [staleSplit]) == nil)
        precondition(SplitMemory.upsert(staleSplit, into: [learned]) == [learned])
        let temporaryTarget = DisplayContext(id: temporary, visibleFrame: target.visibleFrame,
                                             range: target.range, profile: target.profile)
        precondition(DisplayResolver.resolve(.id(temporary.storageKey), displays: [temporaryTarget],
                                             windowFrame: nil, cursor: .zero) == nil)
        precondition(DisplayResolver.resolve(.index(1), displays: [temporaryTarget],
                                             windowFrame: nil, cursor: .zero) == temporaryTarget)

        let middle = CGPoint(x: temporaryTarget.frame.midX, y: temporaryTarget.frame.midY)
        precondition(DisplayResolver.resolve(.cursor, displays: [temporaryTarget],
                                             windowFrame: nil, cursor: middle) == temporaryTarget)
        precondition(DisplayResolver.resolve(.current, displays: [temporaryTarget],
                                             windowFrame: temporaryTarget.frame, cursor: .zero) == temporaryTarget)
        let sameUUID = WindowTopology.disambiguated([1: a, 2: a])
        precondition(sameUUID[1]?.hasTransientStorageKey == true && sameUUID[2]?.hasTransientStorageKey == true)
        var history = WindowTopology.IdentityHistory()
        history.observe([1: a, 2: a])
        let attachments: [CGDirectDisplayID] = [1, 2]
        for number in attachments {
            let alone = history.identify([number: a])[number]!
            precondition(alone.hasTransientStorageKey && history.trustworthyUUID(for: alone) == nil,
                         "A shared UUID became durable when one of its displays disconnected")
            precondition(alone.storedProfile(in: [selectedKey: DisplayProfile(columns: 8)]) == nil)
        }
        let unique = history.identify([3: b])[3]!
        precondition(unique.storageKey == "4-12-8|uuid:b" && history.trustworthyUUID(for: unique) == "b")
        let left = Self.left, right = Self.right
        let duplicate = WindowTopology.Display(number: 2, key: right.key, bounds: right.bounds, uuid: left.uuid)
        precondition(SPI.workspaceIDs(byUUID: ["left-uuid": 11], in: .init(primary: 1, displays: [left, duplicate])) == nil)
        let separate = SPI.workspaceIDs(byUUID: ["left-uuid": 11, "right-uuid": 22],
                                        in: .init(primary: 1, displays: [left, right]))
        precondition(separate == ["left": 11, "right": 22])
        print("PASS: Identical display keys stay distinct; saved profiles, splits and selectors follow only a qualified display")
    }

    @MainActor private static func checkDisplayRefresh() {
        let model = SettingsModel()
        var reads = 0
        let snapshots = OSAllocatedUnfairLock(initialState: [DisplayContext]())
        let service = DisplayService(settings: { model.settings }, snapshotProvider: {
            reads += 1
            return snapshots.withLock { $0 }
        })
        precondition(reads == 1)
        model.settings.appearance = .dark
        model.settings.preview.opacity = 0.42
        service.refreshForSettingsChange()
        precondition(reads == 1, "Appearance edits reread the display snapshot")
        model.settings.defaultGap += 1
        service.refreshForSettingsChange()
        service.refreshForSettingsChange()
        precondition(reads == 2, "A grid edit did not invalidate the snapshot exactly once")
        service.refresh()
        precondition(reads == 3, "An explicit screen refresh reused an old snapshot")
        print("PASS: Appearance-only settings reuse the display snapshot")

        let box = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let id = DisplayID(vendor: 1, model: 2, serial: 3, uuid: nil)
        let range = SizingRule.range(for: box.size, constants: .default)
        var published: [[CGRect]] = []
        service.onChange = { published.append(service.displays.map(\.frame)) }
        snapshots.withLock { $0 = [DisplayContext(id: id, visibleFrame: box, range: range, profile: .init(columns: 2))] }
        service.refresh()
        service.refresh()
        precondition(published == [[box]], "The late DisplayService refresh must publish new geometry exactly once")
        snapshots.withLock { $0 = [DisplayContext(id: id, visibleFrame: box, range: range, profile: .init(columns: 3))] }
        model.settings.defaultGap += 1
        service.refreshForSettingsChange()
        precondition(published == [[box]], "A grid-only profile edit must not masquerade as new screen geometry")
        service.onChange = nil
        print("PASS: A late display refresh publishes its geometry to input without a screen notification")
    }

    /// Settings names the screens from its own snapshot, so it has to hear of any refresh that found others.
    @MainActor private static func checkScreensReplaced() {
        func context(_ serial: UInt32, columns: Int = 2) -> DisplayContext {
            DisplayContext(id: DisplayID(vendor: 71, model: 72, serial: serial, uuid: nil), visibleFrame: left.bounds,
                           range: SizingRule.range(for: left.bounds.size, constants: .default),
                           profile: DisplayProfile(columns: columns))
        }
        let model = SettingsModel()
        final class Seen { var screens: [DisplayContext] = [], reads = 0 }
        let seen = Seen()
        seen.screens = [context(1)]
        var replaced = 0
        let service = DisplayService(settings: { model.settings }, snapshotProvider: { seen.reads += 1; return seen.screens })
        service.onChange = { replaced += 1 }
        service.refresh()
        seen.screens = [context(1, columns: 3)]
        service.refresh()
        precondition(replaced == 0, "Names were read again for the same screens")
        seen.screens = [context(2)]
        service.refresh()
        precondition(replaced == 1, "Waking on another screen left the old screen names")

        model.settings.learnedSplits = [LearnedSplit(key: SplitKey(display: "71-72-9|uuid:late", bundleIDs: ["a", "b"]),
                                                     slots: [], updated: .distantPast)]
        service.refresh()
        let before = seen.reads
        service.refreshForSettingsChange()
        precondition(seen.reads == before + 1, "An ordinary refresh used up the news of a display family an import brought")
        service.refreshForSettingsChange()
        precondition(seen.reads == before + 1, "A display family was registered twice")
        print("PASS: Replaced screens are reported once, and only settings changes register display families")
    }

    private static func checkCrossing() async throws {
        let window = ref(901)
        let before = CGRect(x: 100, y: 80, width: 500, height: 450)
        let goal = CGRect(x: 1_100, y: 90, width: 400, height: 380)
        let topology = WindowTopology(primary: 1, displays: [left, right])
        let fixture = DisplayPlacementFixture(topology: topology, frames: [901: before])
        let actor = fixture.makeService()
        fixture.state.withLock { $0.refusesPosition = 901 }
        let refused = await actor.apply(appKit(goal), to: window, primaryHeight: 800, crossingDisplays: true, destinationKey: "right")
        precondition(refused.failed && fixture.read(window)?.origin == before.origin && fixture.read(window)?.size == goal.size,
                     "Size-only acceptance was reported as a successful cross-display move")
        fixture.state.withLock { $0.refusesPosition = nil }
        let restored = await actor.undoLast().restored
        precondition(restored && fixture.read(window) == before, "An incomplete cross-display move lost its Undo entry")
        let moved = await actor.apply(appKit(goal), to: window, primaryHeight: 800, crossingDisplays: false, destinationKey: "right")
        precondition(moved.landed == appKit(goal) && fixture.read(window) == goal)

        let beforeStale = fixture.state.withLock { $0.writes[901] }
        let ticket = actor.mutationContext.capture()
        fixture.state.withLock { $0.spaces["left"] = 2 }
        actor.mutationContext.invalidateTopology(spaceNotification: true)
        let stale = await WindowMutationScope.$ticket.withValue(ticket) {
            await actor.apply(appKit(before), to: window, primaryHeight: 800, crossingDisplays: true, destinationKey: "left")
        }
        precondition(stale.failed && fixture.state.withLock { $0.writes[901] } == beforeStale)
        let wrongTarget = await actor.apply(appKit(before), to: window, primaryHeight: 800, crossingDisplays: true, destinationKey: "right")
        precondition(wrongTarget.failed && fixture.state.withLock { $0.writes[901] } == beforeStale)
        print("PASS: The actor verifies cross-display placement and retains partial moves, rejecting a stale Space or mismatched goal")
    }

    private static func checkPartialUndo() async {
        let a = ref(911), b = ref(912)
        let aBefore = CGRect(x: 10, y: 30, width: 400, height: 350)
        let bBefore = CGRect(x: 490, y: 35, width: 420, height: 360)
        let aGoal = CGRect(x: 1_010, y: 20, width: 330, height: 300)
        let bGoal = CGRect(x: 1_370, y: 8, width: 360, height: 315)
        let fixture = DisplayPlacementFixture(topology: .init(primary: 1, displays: [left, right]),
                                              frames: [911: aBefore, 912: bBefore])
        let actor = fixture.makeService()
        let batch = await actor.newBatch()
        _ = await actor.apply(appKit(aGoal), to: a, primaryHeight: 800, crossingDisplays: true, batch: batch)
        _ = await actor.apply(appKit(bGoal), to: b, primaryHeight: 800, crossingDisplays: true, batch: batch)
        _ = await actor.finishBatch(batch)
        fixture.state.withLock { $0.refusesPosition = 912 }
        let partial = await actor.undoLast().restored
        precondition(partial && fixture.read(a) == aBefore &&
                     fixture.read(b)?.origin == bGoal.origin && fixture.read(b)?.size == bBefore.size)
        let aWrites = fixture.state.withLock { $0.writes[911] }
        fixture.state.withLock { $0.refusesPosition = nil }
        let retry = await actor.undoLast().restored
        precondition(retry && fixture.read(b) == bBefore && fixture.state.withLock { $0.writes[911] } == aWrites,
                     "Retry did not isolate the remaining app")
        print("PASS: A partly restored batch keeps only its unresolved member for another Undo")
    }

    private static func checkRecovery() async {
        let window = ref(921)
        let above = WindowTopology.Display(number: 3, key: "above", bounds: CGRect(x: 0, y: -800, width: 1_000, height: 800),
                                           uuid: "above-uuid")
        let stored = CGRect(x: 140, y: -80, width: 560, height: 420)
        let fixture = DisplayPlacementFixture(topology: .init(primary: 1, displays: [left, above]), frames: [921: stored])
        let actor = fixture.makeService()
        let goal = CGRect(x: 200, y: 140, width: 500, height: 400)
        _ = await actor.apply(appKit(goal), to: window, primaryHeight: 800, crossingDisplays: false)
        fixture.state.withLock {
            $0.topology = WindowTopology(primary: 1, displays: [left])
            $0.spaces["above"] = nil
        }
        actor.mutationContext.invalidateTopology()
        let restored = await actor.undoLast().restored
        precondition(restored && fixture.read(window) == CGRect(x: 140, y: 0, width: 560, height: 420),
                     "Undo left a title bar out of reach after the upper display disconnected")
        print("PASS: Undo recovers a reachable title bar after a display disconnects")
    }
}
