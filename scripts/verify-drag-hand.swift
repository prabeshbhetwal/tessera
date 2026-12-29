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
    /// Where the button went down.
    private var original = CGPoint.zero
    /// Holds the window server's answers back, as a busy Mac does.
    let slowList = Gate()
    var isAllowed = true
    /// False for a window whose app doesn't answer, or that is no standard window.
    var answers = true
    /// Stamps events as `mach_absolute_time` counts instead of nanoseconds. On Apple silicon the two differ.
    var stampsTicks = false

    init(_ f: ExecutorFixture, dragging index: Int = 0, isReady: Bool = true) {
        self.f = f
        self.index = index
        before = f.frame(index)
        var source = WindowDragMonitor.Source()
        let windows = f.windows, looks = looks, slowList = slowList, height = f.windows.usable.height, rows = f.service.windowRows
        source.taps = false
        source.rows = {
            looks.withLock { $0.all += 1; if Thread.isMainThread { $0.onMain += 1 } }
            slowList.pass()
            return rows()
        }
        source.row = { id in
            looks.withLock { $0.all += 1; if Thread.isMainThread { $0.onMain += 1 } }
            return rows().first { $0[kCGWindowNumber as String] as? CGWindowID == id }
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

    /// `happened` is when the event was made, in seconds of uptime, if its delivery was held up.
    func send(_ type: CGEventType, _ point: CGPoint, happened: Double? = nil) async {
        let at = CGPoint(x: point.x, y: f.windows.usable.height - point.y)
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: at, mouseButton: .left)!
        let timebase = stampsTicks ? EventTime.timebase : 1
        event.timestamp = CGEventTimestamp((happened ?? ProcessInfo.processInfo.systemUptime) * 1e9 / timebase)
        controller.deliver(type, event)
        try? await Task.sleep(for: .milliseconds(12))
    }

    /// ⌥ goes down or comes up, with the pointer still.
    func option(_ isDown: Bool) async {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 58, keyDown: isDown)!
        event.type = .flagsChanged
        event.flags = isDown ? .maskAlternate : []
        controller.deliver(.flagsChanged, event)
        try? await Task.sleep(for: .milliseconds(100))
    }

    func place(_ frame: CGRect, of index: Int) { VerifySnapFollowing.set(f, index, to: frame) }

    /// Presses `point`, or the title bar, as the person does before moving.
    func press(at point: CGPoint? = nil) async {
        original = point ?? CGPoint(x: before.midX, y: before.maxY - 10)
        button.withLock { $0 = true }
        try? await Task.sleep(for: .milliseconds(150))  // the monitor's thread may only just be starting
        let looked = looks.withLock { $0.all }
        await send(.leftMouseDown, original)
        if controller.isListening, !slowList.isArmed { await eventually { self.looks.withLock { $0.all } > looked } }
    }

    /// Presses the title bar and drags. `briskly` takes the window a long way with the very first movement, and `lag` is
    /// the share of the pointer's way that a slow app's window has covered.
    func pickUp(briskly: Bool = false, lag: CGFloat = 1) async {
        if let watcher = f.watchers.watchers[f.key], !watcher.watched.isEmpty {
            await eventually { watcher.baselineTask == nil }
            // What the app's first moved notification does: the layout is the hand's now.
            watcher.adjusting = true
            f.watchers.handAdjusted(f.key)
        }
        await press()
        let jump: CGFloat = briskly ? 300 : 1
        for step in 0...8 {
            let point = CGPoint(x: original.x + jump + CGFloat(step) * 5, y: original.y - CGFloat(step) * 5)
            place(before.offsetBy(dx: (point.x - original.x) * lag, dy: (point.y - original.y) * lag), of: index)
            await send(.leftMouseDragged, point)
            try? await Task.sleep(for: .milliseconds(50))
        }
        // A busy Mac takes longer. A window that is to be left alone never gets a plan.
        for _ in 0..<100 where !controller.hasPlan { try? await Task.sleep(for: .milliseconds(15)) }
    }

    /// Moves the pointer with the button down and every window where it is: a file, or text being selected.
    func dragPointer(to point: CGPoint) async {
        for step in 1...12 {
            await send(.leftMouseDragged, CGPoint(x: original.x + (point.x - original.x) * CGFloat(step) / 12,
                                                  y: original.y + (point.y - original.y) * CGFloat(step) / 12))
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func carry(to point: CGPoint) async {
        place(before.offsetBy(dx: point.x - original.x, dy: point.y - original.y), of: index)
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
