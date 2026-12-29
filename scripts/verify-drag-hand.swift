import AppKit
import os
import TesseraCore

/// A hand dragging one fixture window: the production monitor, controller and executor, with mouse events and frames fed
/// in. No event tap is made and no desktop window moves.
@MainActor
final class DragHand {
    let f: ExecutorFixture
    let index: Int
    let before: CGRect
    private(set) var controller: WindowDragController!
    private(set) var shown: PreviewLayers?
    private(set) var previews = 0
    private(set) var results: [CommandResult] = []
    private(set) var events: [HelpEvent] = []
    private var running = 0
    private let button = OSAllocatedUnfairLock(initialState: false)
    let looks = OSAllocatedUnfairLock(initialState: (all: 0, onMain: 0))
    private var grip = CGPoint.zero
    var isAllowed = true
    /// False for a window whose app doesn't answer, or that is no standard window.
    var answers = true

    init(_ f: ExecutorFixture, dragging index: Int = 0, isReady: Bool = true) {
        self.f = f
        self.index = index
        before = f.frame(index)
        var source = WindowDragMonitor.Source()
        let windows = f.windows, looks = looks, height = f.windows.usable.height
        source.taps = false
        source.rows = {
            looks.withLock { $0.all += 1; if Thread.isMainThread { $0.onMain += 1 } }
            return windows.windowServerRows()
        }
        source.row = { id in
            looks.withLock { $0.all += 1; if Thread.isMainThread { $0.onMain += 1 } }
            return windows.windowServerRows().first { $0[kCGWindowNumber as String] as? CGWindowID == id }
        }
        source.isButtonDown = { [button] in button.withLock { $0 } }
        source.primaryHeight = { height }
        controller = WindowDragController(executor: f.executor, hooks: .init(
            isAllowed: { [weak self] in self?.isAllowed ?? false },
            draw: { [weak self] layers, _, _ in
                self?.shown = layers
                if layers != nil { self?.previews += 1 }
            },
            image: { _, _ in nil },
            run: { [weak self] in self?.run($0) },
            window: { [weak self] dragged in self?.answers == true ? windows.windows.first { $0.windowID == dragged.id } : nil },
            source: source))
        f.executor.onEvent = { [weak self] in self?.events.append($0) }
        CommandBridge.executor = f.executor
        controller.update(isReady: isReady)
    }

    private func run(_ command: Command) {
        running += 1
        Task {
            results.append(await CommandBridge.execute(command, source: .hand))
            running -= 1
        }
    }

    func send(_ type: CGEventType, _ point: CGPoint) async {
        let at = CGPoint(x: point.x, y: f.windows.usable.height - point.y)
        controller.deliver(type, CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: at, mouseButton: .left)!)
        try? await Task.sleep(for: .milliseconds(12))
    }

    func place(_ frame: CGRect, of index: Int) { VerifySnapFollowing.set(f, index, to: frame) }

    /// Presses the title bar and moves until the monitor has seen the window follow, or has had long enough to.
    func pickUp() async {
        grip = CGPoint(x: before.midX, y: before.maxY - 10)
        if let watcher = f.watchers.watchers[f.key], !watcher.watched.isEmpty {
            await eventually { watcher.baselineTask == nil }
            // What the app's first moved notification does: the layout is the hand's now.
            watcher.adjusting = true
            f.watchers.handAdjusted(f.key)
        }
        button.withLock { $0 = true }
        try? await Task.sleep(for: .milliseconds(150))  // the monitor's thread may only just be starting
        await send(.leftMouseDown, grip)
        await send(.leftMouseDragged, CGPoint(x: grip.x + 1, y: grip.y))
        for step in 1...8 {
            let point = CGPoint(x: grip.x + CGFloat(step) * 5, y: grip.y - CGFloat(step) * 5)
            place(before.offsetBy(dx: point.x - grip.x, dy: point.y - grip.y), of: index)
            await send(.leftMouseDragged, point)
            try? await Task.sleep(for: .milliseconds(20))
        }
        // A busy Mac takes longer. A window that is to be left alone never gets a plan.
        for _ in 0..<100 where !controller.hasPlan { try? await Task.sleep(for: .milliseconds(15)) }
    }

    func carry(to point: CGPoint) async {
        place(before.offsetBy(dx: point.x - grip.x, dy: point.y - grip.y), of: index)
        await send(.leftMouseDragged, point)
        try? await Task.sleep(for: .milliseconds(40))
    }

    func letGo(at point: CGPoint, losing: Bool = false) async {
        button.withLock { $0 = false }
        if !losing { await send(.leftMouseUp, point) }
        try? await Task.sleep(for: .milliseconds(60))
        await eventually { self.running == 0 }
    }

    func drag(to point: CGPoint) async {
        await pickUp()
        await carry(to: point)
        await letGo(at: point)
    }

    /// Every window's frame now.
    var frames: [CGRect] { f.windows.windows.indices.map { f.frame($0) } }
    func close() {
        controller.update(isReady: false)
        f.watchers.stop()
        CommandBridge.executor = nil
    }
}
