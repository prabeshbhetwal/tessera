import AppKit
import os
import TesseraCore

/// The real `CommandExecutor` over fixture windows, wired as the app wires it: settings changes reach the watchers.
@MainActor
final class ExecutorFixture {
    typealias Write = @Sendable (CGRect, WindowRef, Bool) -> Bool
    typealias Visible = @Sendable (CGRect, CGFloat, Set<String>, [WindowRef]) -> ManagedWindowGroup

    let windows: ClosePriorityFixture
    let model = SettingsModel()
    /// The Space on the display; change it to switch Spaces.
    let space = OSAllocatedUnfairLock(initialState: UInt64(1))
    let display: DisplayContext
    /// To the right of `display` and the same size, with `secondDisplay`.
    let second: DisplayContext?
    private let connected: OSAllocatedUnfairLock<[DisplayContext]>
    /// Apps that also have a minimised window.
    let minimisedApps = OSAllocatedUnfairLock(initialState: Set<pid_t>())
    /// Windows that aren't on any desktop, such as a background tab.
    let tabs = OSAllocatedUnfairLock(initialState: Set<CGWindowID>())
    /// The windows an app says it has, for one that answers.
    let listed = OSAllocatedUnfairLock(initialState: [pid_t: [CGWindowID?]]())
    let hiddenApps = OSAllocatedUnfairLock(initialState: Set<pid_t>())
    let displays: DisplayService
    let service: WindowService
    let executor: CommandExecutor
    var watchers: SplitWatchers { executor.splitWatcher }
    var key: String { display.id.storageKey }
    var origin: SplitWorkspaceStore.Key { watchers.workspaceKey(key) }

    init(_ windows: ClosePriorityFixture, secondDisplay: Bool = false, gap: Double = 0, layout: GroupLayoutSettings? = nil,
         read: (@Sendable (WindowRef) -> CGRect?)? = nil,
         write: Write? = nil, visible: Visible? = nil, unread: (@Sendable () -> [CGRect])? = nil,
         rows: (@Sendable () -> [[String: Any]])? = nil, onTopologyRead: @escaping @Sendable () -> Void = {}, enhancedUI: EnhancedUI? = nil) {
        self.windows = windows
        // On the first display, wherever the pointer really is.
        PointerLocation.current = { CGPoint(x: 100, y: 100) }
        let model = model
        model.settings.snapSeconds = 0
        model.reducesMotion = { false }
        model.settings.splitSnapRebalanceScope = .everyDisplay
        let display = DisplayContext(
            id: DisplayID(vendor: 81, model: 82, serial: 83, uuid: nil), visibleFrame: windows.usable,
            range: ColumnRange(minCols: 2, maxCols: 6, defaultCols: 6, maxRows: 2,
                               isPortrait: windows.usable.height > windows.usable.width),
            profile: DisplayProfile(columns: 6, gap: gap, padding: 0, groupLayout: layout))
        let second = secondDisplay ? DisplayContext(
            id: DisplayID(vendor: 81, model: 84, serial: 85, uuid: nil),
            visibleFrame: windows.usable.offsetBy(dx: windows.usable.width, dy: 0), range: display.range, profile: display.profile) : nil
        self.display = display
        self.second = second
        let all = [display] + (second.map { [$0] } ?? [])
        let connected = OSAllocatedUnfairLock(initialState: all)
        self.connected = connected
        let key = display.id.storageKey
        let spaces = Dictionary(uniqueKeysWithValues: all.map { ($0.id.storageKey, UInt64(1)) })
        let context = WindowMutationContext(topology: {
            onTopologyRead()
            return WindowTopology(primary: 1, displays: connected.withLock { $0 }.enumerated().map { index, display in
                .init(number: CGDirectDisplayID(index + 1), key: display.id.storageKey, bounds: display.frame)
            })
        }, workspaces: { [space] in spaces.merging([key: space.withLock { $0 }]) { $1 } }, fallbackInterval: .zero)
        service = WindowService(readFrame: read ?? windows.read, writeFrame: write ?? windows.write,
                                visibleWindows: visible ?? { _, _, _, retaining in windows.visible(retaining: retaining) },
                                removalKind: windows.removal, unreadWindows: unread, windowRows: rows ?? windows.windowServerRows,
                                allWindowRows: windows.allWindowServerRows,
                                facts: WindowFacts(hasMinimised: { [minimisedApps] pid in minimisedApps.withLock { $0.contains(pid) } },
                                                   isOnADesktop: { [tabs] id in tabs.withLock { !$0.contains(id) } },
                                                   started: { _ in 1000 },
                                                   listedWindows: { [listed] pid in listed.withLock { $0[pid] } },
                                                   isHidden: { [hiddenApps] pid in hiddenApps.withLock { $0.contains(pid) } }),
                                mutationContext: context, enhancedUI: enhancedUI)
        let displays = DisplayService(settings: { model.settings }, snapshotProvider: { connected.withLock { $0 } })
        self.displays = displays
        let settingsFile = FileManager.default.temporaryDirectory.appending(path: "tessera-verify-executor.json")
        executor = CommandExecutor(model: model, displays: displays, windows: service, presenter: WindowPresenter(),
                                   store: SettingsStore(fileURL: settingsFile))
        let watchers = executor.splitWatcher
        model.onChange = { watchers.configurationChanged($0) }
    }

    func unplugSecond() {
        connected.withLock { [display] in $0 = [display] }
        displays.refresh()
    }

    func replugSecond() {
        connected.withLock { [display, second] in $0 = [display] + [second].compactMap { $0 } }
        displays.refresh()
    }

    /// Where the card for `event` opens now.
    func cardDisplay(for event: HelpEvent?) -> DisplayContext? { event?.cardDisplay(in: displays.displays) }

    /// AppKit frame of the window at `index` now.
    func frame(_ index: Int) -> CGRect {
        CoordinateSpace.fromAX(windows.read(windows.windows[index])!, primaryHeight: windows.usable.height)
    }

    func snap(_ index: Int, to goal: CGRect) async -> ApplyResult {
        // `execute` runs every command under one ticket.
        await WindowMutationScope.$ticket.withValue(service.mutationContext.capture()) {
            await executor.place(windows.windows[index], current: frame(index), goal: goal, destinationKey: key)
        }
    }

    /// ⌃⌥Z, and whether it worked.
    func undo() async -> Bool {
        do { try await executor.undoLast(); return true } catch { return false }
    }

    func saved(_ indices: [Int]) -> LearnedSplit? {
        SplitMemory.lookup(SplitKey(display: key, bundleIDs: indices.map { windows.windows[$0].bundleID }),
                           in: model.settings.learnedSplits)
    }

    static func rect(_ x: CGFloat, _ width: CGFloat) -> CGRect { VerifyClosePriority.rect(x, width) }
}

/// Runs every check of a suite before failing, so one broken guarantee doesn't hide the next.
@MainActor
final class CheckList {
    private var failures: [String] = []

    /// `seen` is printed with a failure.
    func expect(_ passed: Bool, _ claim: String, seen: [String] = []) {
        print(passed ? "PASS: \(claim)" : "FAIL: \(claim)")
        guard !passed else { return }
        failures.append(claim)
        for line in seen { print("  \(line)") }
    }

    func finish() throws { if !failures.isEmpty { throw Failed(claims: failures) } }
    struct Failed: Error { let claims: [String] }
}

/// Waits for `condition` itself, however slow the Mac is. Gives up after 15 seconds, and the check that follows fails.
@MainActor func eventually(_ condition: () async -> Bool) async {
    let clock = ContinuousClock(), deadline = clock.now + .seconds(15)
    while await !condition(), clock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
}

/// Holds whatever passes it once armed, until released. It lets go by itself after 30 seconds, so a check that finds it
/// still `holding` knows that nothing it did meanwhile had to wait for it.
final class Gate: Sendable {
    private enum State { case open, armed, holding }
    private let state = OSAllocatedUnfairLock(initialState: State.open)
    private let semaphore = DispatchSemaphore(value: 0)
    var holding: Bool { state.withLock { $0 == .holding } }
    var isArmed: Bool { state.withLock { $0 != .open } }
    func arm() { state.withLock { $0 = .armed } }
    func pass() {
        guard state.withLock({ if $0 == .armed { $0 = .holding; return true } else { return false } }) else { return }
        _ = semaphore.wait(timeout: .now() + 30)
        state.withLock { $0 = .open }
    }
    func release() { semaphore.signal() }
    @MainActor func waitUntilHolding() async { await eventually { holding } }
}
