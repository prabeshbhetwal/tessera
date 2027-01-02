import AppKit
import CoreGraphics
import os
import TesseraCore

/// The window a drag began on, as the window server listed it. AppKit coordinates.
struct DraggedWindow: Equatable, Sendable {
    let id: CGWindowID
    let pid: pid_t
    /// Where it stood when the button went down.
    let frame: CGRect
    /// The other windows in sight then, front to back.
    let others: [WindowInSight]
}

/// Listens for windows being dragged by hand, and runs only while a feature that needs it is on.
///
/// The tap only listens, on a thread of its own, so it can neither hold back nor change a mouse event. `WindowDragTracker`
/// decides on that thread; windows are looked up on a queue beside it, from the window server's list and never from an
/// app. The main thread hears from it only when a window really starts to move, what to show changes, or it is let go.
final class WindowDragMonitor: @unchecked Sendable {
    enum Output: Equatable, Sendable {
        case began(DraggedWindow)
        case show(WindowDragTracker.Goal?)
        /// Let go at this point (AppKit coordinates). `cancellations` is the count as the button went down.
        case drop(WindowDragTracker.Goal, at: CGPoint, cancellations: Int)
        case ended
    }

    /// Where the monitor looks. The native checks replace it.
    struct Source: Sendable {
        var rows: @Sendable () -> [[String: Any]] = {
            CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        }
        var row: @Sendable (CGWindowID) -> [String: Any]? = {
            (CGWindowListCopyWindowInfo([.optionIncludingWindow], $0) as? [[String: Any]])?.first
        }
        var isButtonDown: @Sendable () -> Bool = { CGEventSource.buttonState(.combinedSessionState, button: .left) }
        var primaryHeight: @Sendable () -> CGFloat = { CGDisplayBounds(CGMainDisplayID()).height }
        /// False feeds the monitor through `deliver` instead of from the mouse.
        var taps = true
    }

    /// How often the button is asked about while a window is dragged, in case its release never arrives.
    static let checkInterval = 0.5
    private static let log = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "window-drag")

    private struct Control {
        var runLoop: CFRunLoop?
        var stopped = false
    }

    private let source: Source
    /// Bumped by Esc and by the Ring opening, from any thread, the moment it happens.
    private let cancellation: DragCancellation
    private let onOutput: @MainActor (Output, Int) -> Void
    private let lookups = DispatchQueue(label: "com.prabeshbhetwal.Tessera.window-drag", qos: .userInteractive)
    private let control = OSAllocatedUnfairLock(uncheckedState: Control())
    /// The press still to be looked up. A newer one takes its place, so fast clicks never queue up.
    private let waiting = OSAllocatedUnfairLock(initialState: (press: Press?.none, isLooking: false))
    private struct Press { let number: Int, point: CGPoint, primaryHeight: CGFloat }
    // Used on the tap's thread only.
    private var tap: CFMachPort?
    private var tracker = WindowDragTracker()
    private var window: DraggedWindow?
    private var cancelledAt = 0
    private var released = CGPoint.zero
    private var primaryHeight: CGFloat = 0

    /// `onOutput` gets the press each output belongs to.
    init(source: Source = Source(), cancellation: DragCancellation = DragCancellation(), onOutput: @escaping @MainActor (Output, Int) -> Void) {
        self.source = source
        self.cancellation = cancellation
        self.onOutput = onOutput
    }

    // MARK: - Any thread

    /// False when the tap can't be created (no permission). A monitor runs once; make another to listen again.
    func start() -> Bool {
        guard source.taps else {
            var context = CFRunLoopSourceContext()
            guard let idle = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context) else { return false }
            listen(UncheckedTap(tap: nil, source: idle))
            return true
        }
        let types: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .flagsChanged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                         eventsOfInterest: mask, callback: windowDragCallback,
                                         userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            Self.log.error("Could not listen for window drags")
            return false
        }
        self.tap = tap
        listen(UncheckedTap(tap: tap, source: runLoopSource))
        return true
    }

    private func listen(_ port: UncheckedTap) {
        // The closure keeps the monitor (the tap's refcon) alive until the run loop ends.
        let thread = Thread { self.run(port) }
        thread.name = "com.prabeshbhetwal.Tessera.window-drag"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func deliver(_ type: CGEventType, _ event: CGEvent) {
        nonisolated(unsafe) let event = event
        perform { $0.receive(type, event) }
    }

    func stop() {
        let runLoop = control.withLockUnchecked { state in
            state.stopped = true
            return state.runLoop
        }
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(CFRunLoopGetCurrent()) }
        CFRunLoopWakeUp(runLoop)
    }

    /// Esc, or anything that makes the drag's plan untrue. The drag itself goes on; Tessera just does nothing with it.
    func cancel() { perform { $0.handle($0.tracker.cancel()) } }

    /// The answer to `began`: what this drag may do, or nil to leave it alone.
    func prepare(_ plan: WindowDragTracker.Plan?, press: Int) {
        perform { $0.handle($0.tracker.prepared(plan, press: press, time: Self.now)) }
    }

    // MARK: - The tap's thread

    private struct UncheckedTap: @unchecked Sendable {
        let tap: CFMachPort?
        let source: CFRunLoopSource
    }

    private func run(_ port: UncheckedTap) {
        let runLoop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(runLoop, port.source, .commonModes)
        let stopped = control.withLockUnchecked { state in
            state.runLoop = runLoop
            return state.stopped
        }
        if !stopped { CFRunLoopRun() }
        control.withLockUnchecked { $0.runLoop = nil; $0.stopped = true }
        if let tap = port.tap { CGEvent.tapEnable(tap: tap, enable: false) }
        CFRunLoopRemoveSource(runLoop, port.source, .commonModes)
        if let tap = port.tap { CFMachPortInvalidate(tap) }
        tap = nil
        handle(tracker.cancel())
    }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }
    /// When the event happened, which can be a while before this thread gets to it. Nil when it doesn't credibly say.
    private static func time(of event: CGEvent) -> Double? {
        EventTime.seconds(event.timestamp, now: now, age: -0.01...1)
    }

    private func perform(_ block: @escaping @Sendable (WindowDragMonitor) -> Void) {
        guard let runLoop = control.withLockUnchecked({ $0.stopped ? nil : $0.runLoop }) else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { block(self) }
        CFRunLoopWakeUp(runLoop)
    }

    private func after(_ seconds: Double, _ block: @escaping @Sendable (WindowDragMonitor) -> Void) {
        lookups.asyncAfter(deadline: .now() + max(0, seconds)) { [weak self] in self?.perform(block) }
    }

    func receive(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .leftMouseDown:
            primaryHeight = source.primaryHeight()
            // A drag whose release was lost ends under its own press number.
            handle(tracker.cancel())
            window = nil
            cancelledAt = cancellation.value
            handle(tracker.down(at: point(event)))
        case .leftMouseDragged:
            var time = Self.now
            if !tracker.hasMoved {
                // Whether the windows were listed before this first movement turns on when it happened.
                guard let happened = Self.time(of: event) else {
                    Self.log.notice("Left a press alone: its first movement has no usable time")
                    return handle(tracker.cancel())
                }
                time = happened
            }
            handle(tracker.dragged(to: point(event), time: time, option: event.flags.contains(.maskAlternate)))
        case .flagsChanged:
            handle(tracker.optionChanged(event.flags.contains(.maskAlternate), time: Self.now))
        case .leftMouseUp:
            waiting.withLock { $0.press = nil }  // a click that is over needs no look
            // Esc or the Ring came first: the drag is over, whatever the order the events reached us in.
            if cancellation.value != cancelledAt { handle(tracker.cancel()) }
            released = point(event)
            handle(tracker.up(at: released, time: Self.now, option: event.flags.contains(.maskAlternate)))
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // Events were missed, the release perhaps among them.
            handle(tracker.cancel())
            after(0.5) {
                guard let tap = $0.tap else { return }
                CGEvent.tapEnable(tap: tap, enable: true)
                if !CGEvent.tapIsEnabled(tap: tap) {
                    Self.log.error("Window drag event tap could not be re-enabled")
                }
            }
        default: break
        }
    }

    private func point(_ event: CGEvent) -> CGPoint { CoordinateSpace.pointFromCG(event.location, primaryHeight: primaryHeight) }

    private func handle(_ actions: [WindowDragTracker.Action]) {
        let press = tracker.press
        for action in actions {
            switch action {
            case let .look(point): look(at: point, press: press)
            case .measure: measure(press: press)
            case .began:
                guard let window else { handle(tracker.cancel()); return }
                send(.began(window), press)
                check(press: press)
            case let .wait(until): after(until - Self.now) { $0.handle($0.tracker.rested(press: press, time: Self.now)) }
            case let .show(goal): send(.show(goal), press)
            case let .drop(goal): send(.drop(goal, at: released, cancellations: cancelledAt), press)
            case .ended: send(.ended, press)
            }
        }
    }

    private func send(_ output: Output, _ press: Int) {
        DispatchQueue.main.async { [onOutput] in MainActor.assumeIsolated { onOutput(output, press) } }
    }

    /// One look at the window server's list for each press while the monitor is on, never on the tap's thread. It is the
    /// only way to know which window was pressed and where it stood: once a drag has begun, both are guesses.
    private func look(at point: CGPoint, press: Int) {
        let next = Press(number: press, point: point, primaryHeight: primaryHeight)
        let starts = waiting.withLock { state in
            state.press = next
            defer { state.isLooking = true }
            return !state.isLooking
        }
        if starts { lookups.async { [weak self] in self?.lookUpWaiting() } }
    }

    private func lookUpWaiting() {
        let press = waiting.withLock { state in
            defer { state.press = nil }
            if state.press == nil { state.isLooking = false }
            return state.press
        }
        guard let press else { return }
        // Stamp when the window server snapshot was taken, before Swift parsing and NSRunningApplication lookups.
        let rows = source.rows(), time = Self.now
        let windows = WindowInSight.list(rows, primaryHeight: press.primaryHeight, withCovers: true)
        let found = windows.first { $0.frame.contains(press.point) }.map { hit in
            DraggedWindow(id: hit.id, pid: hit.pid, frame: hit.frame, others: windows.filter { $0.id != hit.id })
        }
        perform { monitor in
            guard monitor.tracker.press == press.number else { return }
            monitor.window = found
            monitor.handle(monitor.tracker.found(found?.frame, at: time, press: press.number))
        }
        // Behind whatever else is queued, such as a frame read for the drag now under way.
        lookups.async { [weak self] in self?.lookUpWaiting() }
    }

    private func measure(press: Int) {
        guard let window else { return handle(tracker.measured(nil, press: press)) }
        lookups.async { [weak self, source, primaryHeight] in
            let now = source.row(window.id).flatMap { WindowInSight.list([$0], primaryHeight: primaryHeight).first?.frame }
            self?.perform { $0.handle($0.tracker.measured(now, press: press)) }
        }
    }

    private func check(press: Int) {
        after(Self.checkInterval) { monitor in
            guard monitor.tracker.press == press, monitor.tracker.isDragging else { return }
            monitor.handle(monitor.tracker.checked(isDown: monitor.source.isButtonDown(), press: press))
            monitor.check(press: press)
        }
    }
}

private func windowDragCallback(_: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                                _ refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let refcon { Unmanaged<WindowDragMonitor>.fromOpaque(refcon).takeUnretainedValue().receive(type, event) }
    return Unmanaged.passUnretained(event)
}
