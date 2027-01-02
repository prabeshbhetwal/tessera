
import AppKit
import Carbon
import CoreGraphics
import os
import TesseraCore

// Events are values sent straight to TapSession.handle.
private final class InputOutputs: Sendable {
    private let values = OSAllocatedUnfairLock(initialState: [TriggerOutput]())
    func append(_ output: TriggerOutput) { values.withLock { $0.append(output) } }
    func take() -> [TriggerOutput] { values.withLock { value in defer { value.removeAll() }; return value } }
}

private final class FixtureTimers {
    private var pending: [(delay: TimeInterval, run: @Sendable () -> Void)] = []

    func schedule(_ delay: TimeInterval, run: @escaping @Sendable () -> Void) {
        pending.append((delay, run))
    }

    func fireModifierPoll() {
        let expectedInterval = 0.090
        guard let index = pending.firstIndex(where: { abs($0.delay - expectedInterval) < 0.000_001 }) else {
            preconditionFailure("No watchdog scheduled at the 90 ms interval")
        }
        pending.remove(at: index).run()
    }
}

private final class InputFixture {
    let service: InputService
    let tap: TapSession
    private let outputs: InputOutputs
    private var time: TimeInterval = 10
    private let modifierState = OSAllocatedUnfairLock(initialState: CGEventFlags())

    // Native CG flags include the physical side bits as well as the side-agnostic modifier flags.
    static let chordFlags = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue
        | CGEventFlags.maskCommand.rawValue | 0x0001 | 0x0020 | 0x0008)
    static let hotkeyFlags = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue
        | 0x0001 | 0x0020)
    static let undo = HotkeyBinding(id: "undo", hotkey: Hotkey(keyCode: 6, modifiers: [.control, .option]), command: .undo)

    init(height: CGFloat, displayBounds: [CGRect]? = nil,
         liveModifiers: (() -> CGEventFlags)? = nil, isMouseButtonDown: @escaping () -> Bool = { false },
         scheduleTimer: TapSession.TimerScheduler? = nil) {
        let outputs = InputOutputs()
        self.outputs = outputs
        let service = InputService(chord: .default) { output, _ in outputs.append(output) }
        service.updatePrimaryHeight(height, bounds: displayBounds)
        let (config, generation) = service.currentConfig()
        self.tap = TapSession(service: service, config: config, generation: generation,
                              liveModifiers: liveModifiers ?? { [modifierState] in modifierState.withLock { $0 } },
                              isMouseButtonDown: isMouseButtonDown, scheduleTimer: scheduleTimer)
        self.service = service
    }

    func verify(_ expected: [TriggerOutput], _ description: String) {
        let emitted = outputs.take().map { output -> TriggerOutput in
            switch output {
            case let .open(origin, _): .open(origin: origin)
            case let .move(point, _, _): .move(point)
            case .release: .apply
            default: output
            }
        }
        precondition(emitted == expected, "\(description) expected \(expected) but received \(emitted)")
    }

    func modifiers(_ flags: CGEventFlags, at point: CGPoint, settle: Bool = true, code: UInt16 = 0) {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
        event.type = .flagsChanged
        event.flags = flags
        modifierState.withLock { $0 = flags }
        event.location = point
        precondition(event.getIntegerValueField(.keyboardEventKeycode) == Int64(code))
        time += 0.001
        precondition(!tap.handle(.flagsChanged, event, at: time), "modifier events must pass through")
        if settle { advance(TapSession.settleTime + 0.001) }
    }

    func advance(_ seconds: TimeInterval, settle: Bool = true) {
        time += seconds
        if settle { tap.settleCandidate(at: time) }
    }

    @discardableResult
    func key(_ code: CGKeyCode, down: Bool = true, flags: CGEventFlags = []) -> Bool {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        event.flags = flags
        time += 0.001
        return tap.handle(down ? .keyDown : .keyUp, event, at: time)
    }

    @discardableResult
    func mouse(_ type: CGEventType, at point: CGPoint, delta: CGSize = .zero) -> Bool {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!
        event.flags = []  // Quartz fills in the keys really held on this Mac.
        event.setDoubleValueField(.mouseEventDeltaX, value: delta.width)
        event.setDoubleValueField(.mouseEventDeltaY, value: delta.height)
        time += 0.001
        return tap.handle(type, event, at: time)
    }
    @discardableResult
    func scroll(_ points: Int32, momentum: Bool = false) -> Bool {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: points, wheel2: 0, wheel3: 0)!
        event.flags = []
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: Double(points))
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum ? 1 : 0)
        time += 0.001
        return tap.handle(.scrollWheel, event, keyboard: false, at: time)
    }

}

@main private struct VerifyInputReliability {
    @MainActor static func main() {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        precondition(bounds.width > 144 && bounds.height > 144, "The fixture needs a usable Core Graphics display")
        verifyRollingHyper(on: bounds)
        verifyUserSession(on: bounds)
        verifyKeypad(on: bounds)
        verifyActiveKeyboardLayout(on: bounds)
        verifyInstalledKeyboardLayouts()
        verifySingleModifierShortcutBoundary(on: bounds)
        verifyLostReleaseDuringSettle(on: bounds)
        verifyLostRelease(on: bounds)
        verifyExclusions(on: bounds)
        verifyEdges(on: bounds)
        verifyAbortAndTopology(on: bounds)
        verifyConfigAndPairing(on: bounds)
        verifyScrollingAndPresentation(on: bounds)
        verifyAdjacentDisplays()
        verifyNativeDisplayCache(on: bounds)
        verifyEscapeForDrags(on: bounds)
    }

    /// Esc during a window drag is heard, and still reaches the app.
    private static func verifyEscapeForDrags(on bounds: CGRect) {
        let presses = OSAllocatedUnfairLock(initialState: 0)
        let service = InputService(chord: .default, onEscape: { presses.withLock { $0 += 1 } }) { _, _ in }
        service.updatePrimaryHeight(bounds.height, bounds: [bounds])
        let (config, generation) = service.currentConfig()
        let tap = TapSession(service: service, config: config, generation: generation, liveModifiers: { [] })
        for (code, expected) in [(CGKeyCode(0), 0), (KeyCodes.escape, 1), (36, 1)] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
            event.flags = []
            precondition(!tap.handle(.keyDown, event, at: 1), "A key was swallowed with no Ring open")
            precondition(presses.withLock { $0 } == expected, "Key \(code) was taken for Esc, or Esc was missed")
        }
        print("PASS Esc is passed on and heard")
    }

    private static func verifyRollingHyper(on bounds: CGRect) {
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        let fixture = InputFixture(height: bounds.height, displayBounds: [bounds])
        fixture.service.updateChord(TriggerChord(keyCodes: [59, 58]))
        fixture.modifiers(.maskControl, at: point, settle: false)
        fixture.modifiers(InputFixture.hotkeyFlags, at: point, settle: false)
        fixture.advance(0.016)
        fixture.verify([], "An exact-looking prefix waits during the settle interval")
        fixture.modifiers(InputFixture.hotkeyFlags.union(.maskShift), at: point, settle: false)
        fixture.modifiers(InputFixture.chordFlags.union(.maskShift), at: point, settle: false)
        fixture.modifiers([], at: point)
        fixture.verify([], "A rolled Hyper chord never opens or applies the Ring")
        let origin = CoordinateSpace.pointFromCG(point, primaryHeight: bounds.height)
        fixture.modifiers(InputFixture.hotkeyFlags, at: point, settle: false)
        _ = fixture.mouse(.mouseMoved, at: CGPoint(x: point.x + 120, y: point.y))
        fixture.modifiers([], at: point, settle: false)
        fixture.verify([.open(origin: origin), .move(CGPoint(x: origin.x + 120, y: origin.y)), .apply],
                       "A clean quick flick is replayed and applies without waiting for the timer")
        fixture.modifiers(InputFixture.hotkeyFlags, at: point, settle: false)
        fixture.advance(0.034)
        fixture.verify([], "A stable chord remains pending after 34 ms")
        fixture.advance(0.002)
        fixture.verify([.open(origin: origin)], "A stable chord opens by the end of the 35 ms settle interval")
        verifyEventTimes(at: point, bounds: bounds)
        fixture.modifiers(InputFixture.hotkeyFlags.union(.maskShift), at: point)
        precondition(fixture.key(124, flags: InputFixture.hotkeyFlags.union(.maskShift)))
        fixture.verify([.nav(.extendRight)], "Adding Shift after opening extends the selection")
        print("PASS 35 ms chord settle, rolled Hyper, early release and Shift span extension")
    }

    @MainActor private static func verifyUserSession(on bounds: CGRect) {
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        let origin = CoordinateSpace.pointFromCG(point, primaryHeight: bounds.height)
        let fixture = InputFixture(height: bounds.height, displayBounds: [bounds])
        fixture.modifiers(InputFixture.chordFlags, at: point)
        fixture.verify([.open(origin: origin)], "Ring before switching user sessions")
        let center = NSWorkspace.shared.notificationCenter
        center.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        fixture.modifiers([], at: point)
        fixture.verify([.cancel], "Session resignation cancels without applying")
        precondition(!fixture.mouse(.leftMouseDown, at: point))
        center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        fixture.advance(0) // Deliver the tap's resync before the next physical key press.
        fixture.modifiers(InputFixture.chordFlags, at: point)
        fixture.verify([.open(origin: origin)], "A fresh chord after reactivation opens normally")
        center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        fixture.modifiers([], at: point)
        fixture.verify([.cancel], "Session activation also flushes a stale Ring and prevents applying")
        print("PASS both user-session notifications cancel and resynchronise the tap")
    }

    /// A chord that went down 100 ms before its event was handled has settled already, whichever unit its stamp is in.
    private static func verifyEventTimes(at point: CGPoint, bounds: CGRect) {
        let origin = CoordinateSpace.pointFromCG(point, primaryHeight: bounds.height)
        for (name, ticksPerSecond) in [("nanoseconds", 1e9), ("ticks", 1e9 / EventTime.timebase), ("nothing", 0)] {
            let fixture = InputFixture(height: bounds.height, displayBounds: [bounds], liveModifiers: { InputFixture.hotkeyFlags })
            fixture.service.updateChord(TriggerChord(keyCodes: [59, 58]))
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
            event.type = .flagsChanged
            event.flags = InputFixture.hotkeyFlags
            event.location = point
            let handled = TapSession.timestamp
            event.timestamp = CGEventTimestamp((handled - 0.1) * ticksPerSecond)
            precondition(!fixture.tap.handle(.flagsChanged, event), "modifier events must pass through")
            fixture.tap.settleCandidate(at: handled)
            // Without a stamp, all it can go by is when it was handled.
            fixture.verify(ticksPerSecond == 0 ? [] : [.open(origin: origin)], "A chord stamped in \(name)")
        }
        print("PASS event times in nanoseconds, in ticks and missing")
    }

    private static func verifyKeypad(on bounds: CGRect) {
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        let origin = CoordinateSpace.pointFromCG(point, primaryHeight: bounds.height)
        let fixture = InputFixture(height: bounds.height, displayBounds: [bounds])
        fixture.modifiers(InputFixture.chordFlags, at: point)
        _ = fixture.key(69)
        _ = fixture.key(78)
        fixture.verify([.open(origin: origin), .nav(.columnsPlus), .nav(.columnsMinus)], "Keypad plus and minus")
        print("PASS keypad column keys")
    }

    @MainActor private static func verifyActiveKeyboardLayout(on bounds: CGRect) {
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        let origin = CoordinateSpace.pointFromCG(point, primaryHeight: bounds.height)
        let fixture = InputFixture(height: bounds.height, displayBounds: [bounds])
        let keys = KeyNames.columnKeys
        fixture.service.updateColumnKeys(keys)
        fixture.modifiers(InputFixture.chordFlags, at: point)
        for key in [keys.more[0], keys.fewer[0]] {
            let flags = key.modifiers.contains(.shift) ? InputFixture.chordFlags.union(.maskShift) : InputFixture.chordFlags
            precondition(fixture.key(key.keyCode, flags: flags))
            precondition(fixture.key(key.keyCode, down: false))
        }
        fixture.verify([.open(origin: origin), .nav(.columnsPlus), .nav(.columnsMinus)],
                       "The layout used to label Settings also selects the two column actions")
        fixture.service.updateColumnKeys(ColumnKeys { code, shift in code == 43 && !shift ? "=" : nil })
        precondition(fixture.key(43))
        fixture.verify([.nav(.columnsPlus)], "An active Ring uses the replacement layout immediately")
        print("PASS current layout translation and input-source updates while the Ring is open")
    }

    private static func verifyInstalledKeyboardLayouts() {
        guard let sources = TISCreateInputSourceList(nil, true)?.takeRetainedValue() as? [TISInputSource] else {
            preconditionFailure("Could not enumerate macOS keyboard layouts")
        }
        var count = 0
        for source in sources {
            guard let name = TISGetInputSourceProperty(source, kTISPropertyInputSourceID),
                  let value = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { continue }
            let id = Unmanaged<CFString>.fromOpaque(name).takeUnretainedValue() as String
            guard id.hasPrefix("com.apple.keylayout.") else { continue }
            let data = Unmanaged<CFData>.fromOpaque(value).takeUnretainedValue() as Data
            let keys = KeyNames.columnKeys(in: data)
            for (key, nav, step) in [(keys.more[0], NavKey.columnsPlus, 1), (keys.fewer[0], .columnsMinus, -1)] {
                precondition(key.keyCode <= 50 || [93, 94].contains(key.keyCode),
                             "Fallback for \(id) is unreachable on primary key code \(key.keyCode)")
                var machine = TriggerMachine(chord: .default, hotkeys: HotkeyBinding.defaults)
                machine.updateColumnKeys(keys)
                let modifiers = key.modifiers.union([.control, .option])
                let closed = machine.handle(.keyDown(keyCode: key.keyCode, modifiers: modifiers, location: .zero))
                precondition(closed.outputs == [.command(.columns(.delta(step), display: .current))],
                             "The global column shortcut is unreachable on \(id)")
                _ = machine.handle(.flagsChanged(pressedModifiers: TriggerChord.default.keyCodes, location: .zero))
                let open = machine.handle(.keyDown(keyCode: key.keyCode, modifiers: modifiers.union(.command), location: .zero))
                precondition(open.outputs == [.nav(nav)], "The Ring's column shortcut is unreachable on \(id)")
            }
            count += 1
        }
        precondition(count > 0, "No macOS keyboard layouts had Unicode layout data")
        print("PASS both column commands use a typing key in all \(count) installed macOS layouts")
    }

    private static func verifySingleModifierShortcutBoundary(on bounds: CGRect) {
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        let origin = CoordinateSpace.pointFromCG(point, primaryHeight: bounds.height)
        let fixture = InputFixture(height: bounds.height, displayBounds: [bounds])
        fixture.service.updateChord(TriggerChord(keyCodes: [55]))
        fixture.modifiers(.maskCommand, at: point, settle: false)
        precondition(!fixture.key(48, flags: .maskCommand), "Quick Command+Tab must reach macOS")
        fixture.modifiers([], at: point)
        fixture.verify([], "A quick shortcut cancels the still-pending Command Ring")
        fixture.modifiers(.maskCommand, at: point)
        precondition(fixture.key(48, flags: .maskCommand))
        fixture.verify([.open(origin: origin), .nav(.nextDisplay)],
                       "Once open, the Command trigger still owns Tab: a longer hold only shifts this boundary")
        print("PASS single Command shortcut timing boundary")
    }

    private static func verifyLostReleaseDuringSettle(on bounds: CGRect) {
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        precondition(TapSession.settleTime == 0.035)
        let fixture = InputFixture(height: bounds.height, displayBounds: [bounds], liveModifiers: { [] })
        fixture.modifiers(InputFixture.chordFlags, at: point, settle: false)
        fixture.advance(0.034)
        fixture.verify([], "A physical chord waits at 34 ms")
        fixture.advance(0.002)
        fixture.verify([], "A physical chord whose release was lost during settling must never open")
        precondition(!fixture.mouse(.leftMouseDown, at: point), "Lost release swallowed a click")
        precondition(!fixture.scroll(80), "Lost release swallowed a scroll")
        fixture.modifiers(InputFixture.chordFlags, at: point, settle: false)
        fixture.advance(0.036, settle: false)
        precondition(!fixture.scroll(80), "Input arriving before the settle callback opened a released chord")
        fixture.verify([], "Late scroll did not replay an unheld chord")
        fixture.modifiers(InputFixture.chordFlags, at: point, settle: false)
        fixture.advance(0.039, settle: false)
        fixture.modifiers([], at: point, settle: false, code: 55)
        let origin = CoordinateSpace.pointFromCG(point, primaryHeight: bounds.height)
        fixture.verify([.open(origin: origin), .apply], "A delivered release still applies when the settle callback is late")
        let live = OSAllocatedUnfairLock(initialState: InputFixture.chordFlags)
        let fastMotion = InputFixture(height: bounds.height, displayBounds: [bounds], liveModifiers: { live.withLock { $0 } })
        fastMotion.modifiers(InputFixture.chordFlags, at: point, settle: false)
        fastMotion.mouse(.mouseMoved, at: CGPoint(x: point.x + 150, y: point.y))
        live.withLock { $0 = [] }
        fastMotion.advance(0.035)
        fastMotion.modifiers([], at: point, code: 55)
        fastMotion.verify([], "Buffered motion must not apply after the live chord disappears before a release event")
        print("PASS missed release during chord settle passes clicks and scrolling through")
    }

    private static func verifyLostRelease(on bounds: CGRect) {
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        let origin = CoordinateSpace.pointFromCG(point, primaryHeight: bounds.height)
        let state = OSAllocatedUnfairLock(initialState: InputFixture.chordFlags)
        let timers = FixtureTimers()
        let fixture = InputFixture(height: bounds.height, displayBounds: [bounds],
                                   liveModifiers: { state.withLock { $0 } }, scheduleTimer: timers.schedule)
        fixture.modifiers(InputFixture.chordFlags, at: point)
        fixture.verify([.open(origin: origin)], "Held chord before a missing release")
        state.withLock { $0 = [] }
        precondition(!fixture.mouse(.leftMouseDown, at: point), "A click after a missed release must reach the app")
        fixture.verify([.cancel], "Missed release cancels before intercepting a click")
        state.withLock { $0 = InputFixture.chordFlags }
        fixture.modifiers(InputFixture.chordFlags, at: point)
        fixture.verify([.open(origin: origin)], "A complete physical release also rearms")
        // The callback for the old Ring may still run. It must not count against the new Ring.
        state.withLock { $0 = [] }
        timers.fireModifierPoll()
        fixture.verify([], "An old Ring's timer cannot cancel the next Ring")
        timers.fireModifierPoll()
        fixture.verify([], "An isolated state mismatch may be an in-flight genuine flagsChanged")
        timers.fireModifierPoll()
        fixture.verify([.cancel], "The watchdog cancels even without mouse or keyboard events")

        state.withLock { $0 = InputFixture.chordFlags }
        fixture.modifiers(InputFixture.chordFlags, at: point)
        fixture.verify([.open(origin: origin)], "Ring before a modifier event that omits the lost chord")
        state.withLock { $0 = .maskShift }
        fixture.modifiers(.maskShift, at: point, code: 56)
        fixture.verify([.cancel], "An unrelated modifier event must not become a forged chord release")

        let virtual = InputFixture(height: bounds.height, displayBounds: [bounds], liveModifiers: { [] })
        let generic: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
        virtual.modifiers(generic, at: point)
        virtual.tap.checkModifierState()
        virtual.tap.checkModifierState()
        precondition(virtual.mouse(.leftMouseDown, at: point))
        virtual.modifiers([], at: point, code: 54)
        virtual.verify([.open(origin: origin), .anchor(origin), .apply],
                       "A logical-only chord without a matching live snapshot still opens and releases")
        print("PASS missed modifier releases cancel, and logical-only input keeps its explicit release")
    }

    private static func verifyConfigAndPairing(on bounds: CGRect) {
        let fixture = InputFixture(height: bounds.height, displayBounds: [bounds])
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        let origin = CoordinateSpace.pointFromCG(middle, primaryHeight: bounds.height)
        fixture.modifiers(InputFixture.chordFlags, at: middle)
        fixture.service.updateChord(TriggerChord(keyCodes: [56]))
        fixture.service.updateHotkeys([InputFixture.undo], ringKeyNavigation: false)
        precondition(fixture.key(124))
        precondition(fixture.mouse(.rightMouseDown, at: middle))
        fixture.verify([.open(origin: origin), .nav(.right), .cancel], "The open Ring retains its old bindings")
        precondition(fixture.key(124, down: false))
        precondition(fixture.mouse(.rightMouseUp, at: middle))
        precondition(!fixture.mouse(.rightMouseUp, at: middle))
        fixture.modifiers([], at: middle)
        precondition(fixture.key(6, flags: InputFixture.hotkeyFlags))
        precondition(fixture.key(6, down: false))
        fixture.verify([.command(.undo)], "A configuration queued while open was applied after cancellation")
        fixture.modifiers(InputFixture.chordFlags, at: middle)
        fixture.verify([], "The former chord was replaced")
        fixture.modifiers(.maskShift, at: middle)
        fixture.modifiers([], at: middle)
        fixture.verify([.open(origin: origin), .apply], "The new chord releases normally")
        print("PASS deferred input settings and right-button pairing across a cancelled Ring")
    }

    private static func verifyScrollingAndPresentation(on bounds: CGRect) {
        let fixture = InputFixture(height: bounds.height, displayBounds: [bounds])
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        let origin = CoordinateSpace.pointFromCG(middle, primaryHeight: bounds.height)
        fixture.modifiers(InputFixture.chordFlags, at: middle)
        precondition(fixture.scroll(190))
        precondition(fixture.scroll(240, momentum: true))
        precondition(fixture.scroll(50))
        fixture.modifiers([], at: middle)
        fixture.verify([.open(origin: origin), .step(3), .step(1), .apply], "A swipe burst emits every step and ignores momentum")
        precondition(!fixture.scroll(120))
        var events: [TriggerOutput] = [.open(origin: origin)]
        events += (0..<240).map { .move(CGPoint(x: origin.x + Double($0), y: origin.y)) }
        events += [.anchor(origin), .move(origin), .move(middle), .apply]
        events += [.open(origin: origin), .move(middle), .move(origin), .cancel]
        let presented = events.indices.filter { events.presentsOutput(at: $0) }.map { events[$0] }
        precondition(presented == [.open(origin: origin), events[240], .anchor(origin), .move(middle), .apply,
                                   .open(origin: origin), .move(origin), .cancel])
        print("PASS multi-step scrolling and ordered render boundaries, 244 movement samples with 3 presentations")
    }

    private static func verifyNativeDisplayCache(on bounds: CGRect) {
        let cached = InputService.cachedDisplayBounds()
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        precondition(cached.contains { $0.contains(middle) }, "Quartz has a main display but the production cache omitted it")
        if cached.count == 1 {
            let fixture = InputFixture(height: bounds.height)
            let left = CGPoint(x: bounds.minX, y: bounds.midY)
            let origin = CoordinateSpace.pointFromCG(left, primaryHeight: bounds.height)
            fixture.modifiers(InputFixture.chordFlags, at: left)
            fixture.mouse(.mouseMoved, at: left, delta: CGSize(width: -50, height: 0))
            fixture.verify([.open(origin: origin), .move(CGPoint(x: origin.x - 50, y: origin.y))],
                           "Production display enumeration preserves the native left boundary")
        }
        print("PASS the production display cache includes the primary display and clips motion at its single-display boundary")
    }

    private static func verifyAdjacentDisplays() {
        let left = CGRect(x: -900, y: -100, width: 900, height: 700)
        let right = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let fixture = InputFixture(height: right.height, displayBounds: [right, left])
        let origin = CGPoint(x: -10, y: 250)
        fixture.modifiers(InputFixture.chordFlags, at: origin)
        _ = fixture.mouse(.mouseMoved, at: CGPoint(x: 0, y: 250), delta: CGSize(width: 10, height: 0))
        _ = fixture.mouse(.mouseMoved, at: CGPoint(x: 20, y: 250), delta: CGSize(width: 20, height: 0))
        fixture.modifiers([], at: CGPoint(x: 20, y: 250))
        fixture.verify([.open(origin: CGPoint(x: -10, y: 550)), .move(CGPoint(x: 0, y: 550)),
                        .move(CGPoint(x: 20, y: 550)), .apply], "Crossing a shared display edge retains native coordinates")
        print("PASS cached display geometry at a shared edge with a negative-offset secondary display")
    }

    private static func verifyExclusions(on bounds: CGRect) {
        let fixture = InputFixture(height: bounds.height, displayBounds: [bounds])
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        fixture.service.setFrontmostExcluded(true)
        fixture.service.updateHotkeys([InputFixture.undo], ringKeyNavigation: true)
        precondition(!fixture.key(6, flags: InputFixture.hotkeyFlags), "Config changed the excluded-app policy")
        fixture.modifiers(InputFixture.chordFlags, at: middle)
        fixture.verify([], "Excluded app should receive both the shortcut and chord")
        fixture.modifiers([], at: middle)

        fixture.service.setFrontmostExcluded(false)
        precondition(fixture.key(6, flags: InputFixture.hotkeyFlags), "The shortcut was not actually configured")
        fixture.verify([.command(.undo)], "The same native shortcut works in an allowed app")
        precondition(fixture.key(6, down: false), "Shortcut key-up was not paired")

        // Synthetic keyboards (Universal Control / VNC / Karabiner) emit generic flags without device side bits.
        let genericHotkeyFlags: CGEventFlags = [.maskControl, .maskAlternate]
        precondition(fixture.key(6, flags: genericHotkeyFlags), "Generic-flag shortcut failed for virtual keyboard")
        fixture.verify([.command(.undo)], "Generic-flag shortcut fires command")
        precondition(fixture.key(6, down: false), "Generic-flag key-up paired")
        let genericChordFlags: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
        let origin = CoordinateSpace.pointFromCG(middle, primaryHeight: bounds.height)
        fixture.modifiers(genericChordFlags, at: middle)
        fixture.verify([.open(origin: origin)], "Generic-flag chord opens Ring for virtual keyboard")
        fixture.modifiers([], at: middle)
        fixture.verify([.apply], "Generic-flag chord release applies")

        fixture.modifiers(InputFixture.chordFlags, at: middle)
        fixture.verify([.open(origin: origin)], "Default chord opens in the allowed app")
        precondition(fixture.mouse(.leftMouseDown, at: middle), "Ring click was not captured")
        fixture.verify([.anchor(origin)], "Ring consumes the click with an anchor output")
        fixture.service.setFrontmostExcluded(true)
        precondition(!fixture.key(123), "Excluded app lost its new arrow-key input")
        fixture.verify([.cancel], "An excluded app cancels an open Ring")
        precondition(fixture.mouse(.leftMouseUp, at: middle), "Already intercepted mouse-down lost its release pair")
        fixture.modifiers([], at: middle)
        fixture.verify([], "Cancelling into an excluded app must not apply on release")
        print("PASS excluded apps retain native keys and receive no command across tap reconfiguration")
    }

    private static func verifyEdges(on bounds: CGRect) {
        let fixture = InputFixture(height: bounds.height, displayBounds: [bounds])
        let left = CGPoint(x: bounds.minX, y: bounds.midY)
        let leftOrigin = CoordinateSpace.pointFromCG(left, primaryHeight: bounds.height)
        fixture.modifiers(InputFixture.chordFlags, at: left)
        fixture.verify([.open(origin: leftOrigin)], "Left-edge Ring origin")
        precondition(!fixture.mouse(.mouseMoved, at: left, delta: CGSize(width: -50, height: 0)))
        precondition(fixture.mouse(.leftMouseDown, at: left))
        let translatedLeft = CGPoint(x: leftOrigin.x - 50, y: leftOrigin.y)
        fixture.verify([.move(translatedLeft), .anchor(leftOrigin)], "Clipped motion and the on-screen click keep their separate coordinates")
        precondition(fixture.mouse(.leftMouseUp, at: left))

        let inward = CGPoint(x: left.x + 50, y: left.y)
        _ = fixture.mouse(.mouseMoved, at: inward, delta: CGSize(width: 50, height: 0))
        fixture.verify([.move(leftOrigin)], "Reversing the same physical travel returns to the virtual origin")
        fixture.modifiers([], at: inward)
        fixture.verify([.apply], "Chord release remains the regular apply event")

        let top = CGPoint(x: bounds.midX, y: bounds.minY)
        let topOrigin = CoordinateSpace.pointFromCG(top, primaryHeight: bounds.height)
        fixture.modifiers(InputFixture.chordFlags, at: top)
        fixture.verify([.open(origin: topOrigin)], "Each Ring starts with no earlier translation")
        _ = fixture.mouse(.leftMouseDragged, at: top, delta: CGSize(width: 0, height: -38))
        let translatedTop = CGPoint(x: topOrigin.x, y: topOrigin.y + 38)
        fixture.verify([.move(translatedTop)], "Synthetic native top-edge drag converts CG's y-down delta to y-up")
        fixture.modifiers([], at: top)
        fixture.verify([.apply], "Top-edge release")
        print("PASS native edge movement is reversible, with on-screen click coordinates and correct vertical sign")
    }

    private static func verifyAbortAndTopology(on bounds: CGRect) {
        let right = bounds.offsetBy(dx: bounds.width, dy: bounds.height / 2)
        let above = bounds.offsetBy(dx: bounds.width / 2, dy: -bounds.height)
        let screens = [bounds, right, above]
        precondition(TapSession.sharedEdges(of: bounds, at: CGPoint(x: bounds.minX, y: bounds.minY), in: screens).isEmpty)
        precondition(TapSession.sharedEdges(of: bounds, at: CGPoint(x: bounds.maxX - 1, y: bounds.minY), in: screens) == [.maxY])
        precondition(TapSession.sharedEdges(of: bounds, at: CGPoint(x: bounds.minX, y: bounds.midY), in: screens) == [.maxX])
        let dragging = InputFixture(height: bounds.height, displayBounds: [bounds], isMouseButtonDown: { true })
        dragging.modifiers(InputFixture.chordFlags, at: bounds.origin)
        dragging.verify([], "A held mouse button keeps a drag out of the Ring")
        let fixture = InputFixture(height: bounds.height, displayBounds: [bounds])
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        let origin = CoordinateSpace.pointFromCG(middle, primaryHeight: bounds.height)
        fixture.modifiers(InputFixture.chordFlags, at: middle)
        fixture.verify([.open(origin: origin)], "Ring opens before abort")
        precondition(fixture.key(124))
        fixture.verify([.nav(.right)], "Open Ring captured Right Arrow")
        fixture.service.abortSession()
        fixture.service.updateHotkeys([InputFixture.undo], ringKeyNavigation: true)
        precondition(fixture.key(124, down: false), "Abort and reconfiguration lost a swallowed keyboard release")
        precondition(!fixture.key(123), "An aborted Ring captured another arrow")
        fixture.modifiers(InputFixture.chordFlags, at: middle)
        fixture.verify([], "Abort did not silently reopen a still-held chord")
        fixture.modifiers([], at: middle)
        fixture.modifiers(InputFixture.chordFlags, at: middle)
        fixture.verify([.open(origin: origin)], "Fully releasing the chord rearms the Ring")

        let height = bounds.height + 100
        fixture.service.updatePrimaryHeight(height, cancelSelection: true, bounds: [bounds])
        _ = fixture.mouse(.mouseMoved, at: middle, delta: CGSize(width: 18, height: 0))
        fixture.modifiers([], at: middle)
        fixture.verify([], "Display updates abort an old Ring without committing")
        fixture.modifiers(InputFixture.chordFlags, at: middle)
        let refreshedOrigin = CoordinateSpace.pointFromCG(middle, primaryHeight: height)
        fixture.verify([.open(origin: refreshedOrigin)], "Next Ring uses the updated primary-height transform")
        let next = CGPoint(x: middle.x + 32, y: middle.y + 18)
        _ = fixture.mouse(.mouseMoved, at: next, delta: CGSize(width: 16, height: 9))
        fixture.verify([.move(CoordinateSpace.pointFromCG(next, primaryHeight: height))], "On-display motion stays at exact native coordinates")
        print("PASS app abort and display changes reset the Ring without losing release pairs or shifting interior motion")
    }
}
