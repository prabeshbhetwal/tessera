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
    let service: WindowService
    let executor: CommandExecutor
    var watchers: SplitWatchers { executor.splitWatcher }
    var key: String { display.id.storageKey }
    var origin: SplitWorkspaceStore.Key { watchers.workspaceKey(key) }

    init(_ windows: ClosePriorityFixture, write: Write? = nil, visible: Visible? = nil,
         onTopologyRead: @escaping @Sendable () -> Void = {}, enhancedUI: EnhancedUI? = nil) {
        self.windows = windows
        let model = model
        model.settings.snapSeconds = 0
        model.settings.splitSnapRebalanceScope = .everyDisplay
        let display = DisplayContext(
            id: DisplayID(vendor: 81, model: 82, serial: 83, uuid: nil), visibleFrame: windows.usable,
            range: ColumnRange(minCols: 2, maxCols: 6, defaultCols: 6, maxRows: 2, isPortrait: false),
            profile: DisplayProfile(columns: 6, gap: 0, padding: 0))
        self.display = display
        let key = display.id.storageKey
        let context = WindowMutationContext(topology: {
            onTopologyRead()
            return WindowTopology(primary: 1, displays: [.init(number: 1, key: key, bounds: display.frame)])
        }, workspaces: { [space] in [key: space.withLock { $0 }] }, fallbackInterval: .zero)
        service = WindowService(readFrame: windows.read, writeFrame: write ?? windows.write,
                                visibleWindows: visible ?? { _, _, _, retaining in windows.visible(retaining: retaining) },
                                removalKind: windows.removal, mutationContext: context, enhancedUI: enhancedUI)
        let displays = DisplayService(settings: { model.settings }, displays: [display])
        let settingsFile = FileManager.default.temporaryDirectory.appending(path: "tessera-verify-executor.json")
        executor = CommandExecutor(model: model, displays: displays, windows: service, presenter: WindowPresenter(),
                                   store: SettingsStore(fileURL: settingsFile))
        let watchers = executor.splitWatcher
        model.onChange = { watchers.configurationChanged($0) }
    }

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

    func expect(_ passed: Bool, _ claim: String) {
        print(passed ? "PASS: \(claim)" : "FAIL: \(claim)")
        if !passed { failures.append(claim) }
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
    func arm() { state.withLock { $0 = .armed } }
    func pass() {
        guard state.withLock({ if $0 == .armed { $0 = .holding; return true } else { return false } }) else { return }
        _ = semaphore.wait(timeout: .now() + 30)
        state.withLock { $0 = .open }
    }
    func release() { semaphore.signal() }
    @MainActor func waitUntilHolding() async { await eventually { holding } }
}
