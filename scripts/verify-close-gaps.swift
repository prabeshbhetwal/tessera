import AppKit
import TesseraCore

extension VerifyClosePriority {
    // The right-hand pair overlap by 132 points. Closing the second column leaves 768 points on its other side.
    private static func overlappingRow(minimumWidths: [Int: CGFloat] = [:]) -> ClosePriorityFixture {
        ClosePriorityFixture([
            ("browser", rect(0, 768)), ("closing", rect(768, 768)), ("panel", rect(1536, 900)),
            ("messages", rect(2304, 768)), ("workbench", rect(3072, 768))
        ], frontToBack: [2, 3, 0, 4, 1], minimumWidths: minimumWidths)
    }

    @MainActor static func verifyCloseGaps() async throws {
        for preferred in [false, true] { try await verifySequentialGapRecovery(preferred: preferred) }
        print("PASS: Successive closes fill an overlapping row in screen order and honour a wider saved browser size")
        try await verifyRapidDepartures()
        try await verifyReservedTile()
        try await verifyInfeasibleRecovery()
        try await verifyCompactThreePaneClose()
    }

    @MainActor private static func verifyRapidDepartures() async throws {
        let fixture = ClosePriorityFixture([
            ("browser", rect(0, 500)), ("closing", rect(480, 480)), ("second", rect(960, 480)),
            ("chat", rect(1440, 960)), ("search", rect(1920, 480)), ("daybook", rect(2400, 630)),
            ("video", rect(2720, 640)), ("codex", rect(3360, 480))
        ], frontToBack: [4, 6, 7, 0, 3, 1, 2, 5], minimumWidths: [0: 500, 3: 620, 4: 500, 5: 530, 6: 610, 7: 500])
        let (watchers, _, display) = setup(fixture)
        defer { watchers.stop() }
        let key = display.id.storageKey
        watchers.watch(fixture.visible(retaining: fixture.windows), display: display)
        func close(_ index: Int) {
            fixture.remove(index)
            watchers.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[index].element)
        }
        func tiles(_ survivors: [Int]) -> Bool {
            let live = fixture.visible().sorted { $0.frame.minX < $1.frame.minX }
            return live.map(\.window) == survivors.map { fixture.windows[$0] } && watchers.watchers[key]?.watches(live) == true
                && live.first?.frame.minX == 0 && live.last.map { abs($0.frame.maxX - ClosePriorityFixture.usable.maxX) <= 1 } == true
                && zip(live, live.dropFirst()).allSatisfy { abs($0.frame.maxX - $1.frame.minX) <= 1 }
        }
        close(1)
        try await wait(for: .overlappingRecovery) { tiles([0, 2, 3, 4, 5, 6, 7]) && watchers.pendingFills[key] != nil }
        close(2)
        close(3)
        try await wait(for: .overlappingRecovery) { tiles([0, 4, 5, 6, 7]) && watchers.pendingFills[key] == nil }
        print("PASS: Two more closes during recovery shrink eight managed windows to seven, then five, with every tile exposed")
    }

    @MainActor private static func verifySequentialGapRecovery(preferred: Bool) async throws {
        let fixture = overlappingRow()
        let (watchers, model, display) = setup(fixture)
        defer { watchers.stop() }
        let key = display.id.storageKey
        var history = split(["browser", "other"], widths: [1288, 2552], updated: 1, display: key)
        history.recordResize(history.slots[0], usable: ClosePriorityFixture.usable)
        model.settings.learnedSplits = preferred ? [history] : []
        watchers.watch(fixture.visible(), display: display)

        for (closing, survivors) in [(1, [0, 2, 3, 4]), (2, [0, 3, 4])] {
            fixture.remove(closing)
            watchers.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[closing].element)
            try await wait(for: .overlappingRecovery) {
                let live = fixture.visible().sorted { $0.frame.minX < $1.frame.minX }
                return watchers.pendingFills[key] == nil && watchers.watchers[key]?.watches(live) == true
                    && live.map(\.window) == survivors.map { fixture.windows[$0] }
                    && (!preferred || live.first?.frame.width == 1288)
                    && live.first?.frame.minX == 0 && live.last?.frame.maxX == ClosePriorityFixture.usable.maxX
                    && zip(live, live.dropFirst()).allSatisfy { abs($0.frame.maxX - $1.frame.minX) <= 1 }
            }
        }
    }

    @MainActor private static func verifyReservedTile() async throws {
        let fixture = overlappingRow()
        let (watchers, model, display) = setup(fixture)
        defer { watchers.stop() }
        model.settings.splitOnMinimise = .leaveSpace
        watchers.watch(fixture.visible(), display: display)
        let key = display.id.storageKey
        fixture.remove(0, minimised: true)
        fixture.remove(1)
        watchers.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[1].element)
        try await wait(for: .reservationLost) {
            watchers.pendingFills[key] == nil
                && watchers.workspaceStore[watchers.workspaceKey(key)]?.reserved.contains { $0.window == fixture.windows[0] } == true
        }
        guard fixture.state.withLock({ $0.writes.isEmpty }) else { throw Failure.reservationLost }
        print("PASS: A reserved minimised tile prevents a whole-row rebuild")
    }

    @MainActor private static func verifyInfeasibleRecovery() async throws {
        let fixture = overlappingRow(minimumWidths: [0: 1100, 2: 1100, 3: 1100, 4: 1100])
        let (watchers, _, display) = setup(fixture)
        defer { watchers.stop() }
        let key = display.id.storageKey
        watchers.watch(fixture.visible(), display: display)
        fixture.remove(1)
        watchers.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[1].element)
        try await wait(for: .infeasibleRecovery) {
            guard watchers.pendingFills[key] == nil, let record = watchers.workspaceStore[watchers.workspaceKey(key)] else { return false }
            return record.recoveryPending && record.recovery?.group.count == 5 && record.retryAfter != nil
        }
        print("PASS: An infeasible row keeps the departed tile on record for retry")
    }

    @MainActor private static func verifyCompactThreePaneClose() async throws {
        let usable = CGRect(x: 0, y: 0, width: 1800, height: 1130)
        let topLeft = CGRect(x: 0, y: 565, width: 900, height: 565)
        let bottomLeft = CGRect(x: 0, y: 0, width: 900, height: 565)
        let rightHalf = CGRect(x: 900, y: 0, width: 900, height: 1130)
        let leftHalf = CGRect(x: 0, y: 0, width: 900, height: 1130)

        func runClose(closing: Int, expected: [(Int, CGRect)]) async throws {
            let slots = [("fixture.t3code", topLeft), ("fixture.unisync", bottomLeft), ("fixture.antigravity", rightHalf)]
            let fixture = ClosePriorityFixture(slots, frontToBack: [1, 2, 0], usable: usable)
            let model = SettingsModel()
            model.settings.snapSeconds = 0
            let display = DisplayContext(
                id: DisplayID(vendor: 1552, model: 41039, serial: 999, uuid: nil), visibleFrame: usable,
                range: ColumnRange(minCols: 2, maxCols: 2, defaultCols: 2, maxRows: 2, isPortrait: false),
                profile: DisplayProfile(columns: 2, gap: 0, padding: 0))
            let key = display.id.storageKey
            var t3Solo = LearnedSplit(
                key: SplitKey(display: key, bundleIDs: ["fixture.t3code"]),
                slots: [Slot(bundleID: "fixture.t3code", rect: UnitRect(x: 0, y: 0, width: 1, height: 1))],
                updated: Date(timeIntervalSinceReferenceDate: 1))
            t3Solo.recordResize(t3Solo.slots[0], usable: usable)
            var agySolo = LearnedSplit(
                key: SplitKey(display: key, bundleIDs: ["fixture.antigravity"]),
                slots: [Slot(bundleID: "fixture.antigravity", rect: UnitRect(x: 0, y: 0, width: 1, height: 1))],
                updated: Date(timeIntervalSinceReferenceDate: 2))
            agySolo.recordResize(agySolo.slots[0], usable: usable)
            model.settings.learnedSplits = [t3Solo, agySolo]

            let context = WindowMutationContext(topology: {
                WindowTopology(primary: 1, displays: [.init(number: 1, key: key, bounds: display.frame)])
            }, workspaces: { [key: 1] })
            let service = WindowService(readFrame: fixture.read, writeFrame: fixture.write,
                                        visibleWindows: { _, _, _, retaining in fixture.visible(retaining: retaining) },
                                        removalKind: fixture.removal, mutationContext: context)
            let displays = DisplayService(settings: { model.settings }, displays: [display])
            let watchers = SplitWatchers(windows: service, displays: displays, model: model)
            defer { watchers.stop() }
            watchers.watch(fixture.visible(), display: display)

            fixture.remove(closing)
            watchers.watchers[key]?.handle(kAXUIElementDestroyedNotification, element: fixture.windows[closing].element)
            try await wait(for: .overlappingRecovery) {
                let live = fixture.visible()
                guard watchers.pendingFills[key] == nil, watchers.watchers[key]?.watches(live) == true,
                      live.count == expected.count else { return false }
                return expected.allSatisfy { index, target in
                    live.first(where: { $0.window == fixture.windows[index] })
                        .map { WindowService.matches($0.frame, target) } ?? false
                }
            }
        }

        try await runClose(closing: 1, expected: [(0, leftHalf), (2, rightHalf)])
        try await runClose(closing: 2, expected: [
            (0, CGRect(x: 0, y: 565, width: 1800, height: 565)),
            (1, CGRect(x: 0, y: 0, width: 1800, height: 565)),
        ])
        print("PASS: Closing a corner or full-height side of a 3-pane split expands the remaining neighbours into the vacancy")
    }
}
