import ApplicationServices
import CoreGraphics
import Foundation
import os
import TesseraCore

/// Owns the global event tap on a dedicated thread. The callback converts each event to an
/// `InputEvent`, feeds the tap-thread-confined `TriggerMachine`, forwards outputs, and decides
/// suppression synchronously. It never blocks.
final class InputService: @unchecked Sendable {
    /// Everything the tap thread's `TriggerMachine` is built from.
    fileprivate struct MachineConfig: Sendable {
        var chord: TriggerChord
        var hotkeys: [HotkeyBinding] = []
        var ringKeyNavigation = true
    }

    private struct Shared: Sendable {
        var config: MachineConfig
        /// Bumped on every config change so the tap thread can detect it without comparing arrays.
        var generation = 0
        var primaryHeight: CGFloat = 0
        var displayBounds: [CGRect] = []
        /// Frontmost app is on the excluded list: the machine opens no ring and fires no hotkeys.
        var frontmostExcluded = false
        /// Main asked to drop an open ring it can't show (no window, no permission).
        var abortRequested = false
        var session: TapSession?
    }

    fileprivate static let logger = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "InputService")

    fileprivate let onOutput: @Sendable (TriggerOutput) -> Void
    fileprivate let onPermissionLost: (@Sendable () -> Void)?
    private let shared: OSAllocatedUnfairLock<Shared>

    init(chord: TriggerChord, onPermissionLost: (@Sendable () -> Void)? = nil,
         onOutput: @escaping @Sendable (TriggerOutput) -> Void) {
        self.onOutput = onOutput
        self.onPermissionLost = onPermissionLost
        self.shared = OSAllocatedUnfairLock(initialState: Shared(config: MachineConfig(chord: chord)))
    }

    /// Creates the tap and starts its thread. False when the tap can't be created (no permission).
    func start() -> Bool {
        if shared.withLock({ $0.session != nil }) { return true }

        let (config, generation) = currentConfig()
        let session = TapSession(service: self, config: config, generation: generation)
        guard session.prepareTaps() else {
            Self.logger.error("Could not create keyboard and pointer event taps")
            return false
        }
        shared.withLock { $0.session = session }

        // The thread's closure keeps `session` (the refcon) alive until the run loop exits.
        let thread = Thread { session.run() }
        thread.name = "com.prabeshbhetwal.Tessera.event-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    func stop() {
        let session = shared.withLock { state -> TapSession? in
            defer { state.session = nil }
            return state.session
        }
        session?.stop()
    }

    /// Takes effect on the tap thread at the next event while the menu is closed.
    func updateChord(_ c: TriggerChord) {
        shared.withLock {
            guard $0.config.chord != c else { return }
            $0.config.chord = c
            $0.generation += 1
        }
    }

    /// Like `updateChord`: takes effect at the next event while the ring is closed.
    func updateHotkeys(_ bindings: [HotkeyBinding], ringKeyNavigation: Bool) {
        shared.withLock {
            guard $0.config.hotkeys != bindings || $0.config.ringKeyNavigation != ringKeyNavigation else { return }
            $0.config.hotkeys = bindings
            $0.config.ringKeyNavigation = ringKeyNavigation
            $0.generation += 1
        }
    }

    /// Cache Core Graphics coordinates before entering the tap callback.
    func updatePrimaryHeight(_ height: CGFloat, cancelSelection: Bool = false, bounds: [CGRect]? = nil) {
        let currentBounds = bounds ?? Self.cachedDisplayBounds()
        let session = shared.withLock { state -> TapSession? in
            state.primaryHeight = height
            state.displayBounds = currentBounds
            if cancelSelection { state.abortRequested = true }
            return state.session
        }
        if cancelSelection { session?.wakeForAbort() }
    }

    fileprivate static func cachedDisplayBounds() -> [CGRect] {
        // A headless session can report no active displays while an online display still has a valid
        // event coordinate space. Keep that geometry available without asking Quartz in the callback.
        func collect(_ read: (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError)
            -> [CGRect] {
            var total: UInt32 = 0
            guard read(0, nil, &total) == .success else { return [] }
            let capacity = max(16, total)
            var ids = [CGDirectDisplayID](repeating: 0, count: Int(capacity))
            guard read(capacity, &ids, &total) == .success else { return [] }
            return ids.prefix(Int(total)).map(CGDisplayBounds).filter {
                !$0.isEmpty && !$0.isInfinite && $0.minX.isFinite && $0.minY.isFinite
                    && $0.maxX.isFinite && $0.maxY.isFinite
            }
        }

        let active = collect(CGGetActiveDisplayList)
        return active.isEmpty ? collect(CGGetOnlineDisplayList) : active
    }

    /// Call from main when the frontmost app changes or the excluded list changes.
    func setFrontmostExcluded(_ excluded: Bool) {
        shared.withLock { $0.frontmostExcluded = excluded }
    }

    /// Closes an open ring without outputs (main already handled the session ending).
    func abortSession() {
        let session = shared.withLock { state -> TapSession? in
            state.abortRequested = true
            return state.session
        }
        session?.wakeForAbort()
    }

    fileprivate func snapshot() -> (generation: Int, primaryHeight: CGFloat, bounds: [CGRect], excluded: Bool, abort: Bool) {
        shared.withLock { state in
            defer { state.abortRequested = false }
            return (state.generation, state.primaryHeight, state.displayBounds,
                    state.frontmostExcluded, state.abortRequested)
        }
    }

    fileprivate func currentConfig() -> (config: MachineConfig, generation: Int) {
        shared.withLock { ($0.config, $0.generation) }
    }

}

/// Both ports use the same run loop and machine. The pointer port stays active through any owed button-ups.
private final class TapSession: @unchecked Sendable {
    private struct Control {
        var runLoop: CFRunLoop?
        var stopped = false
    }

    private struct Port {
        let tap: CFMachPort
        let source: CFRunLoopSource
    }

    let service: InputService
    private var machine: TriggerMachine
    private var generation: Int
    private var pointer: GesturePointer?
    private var keyboardPort: Port?
    private var pointerPort: Port?
    private var pointerEnabled = false
    private var recoveringKeyboard = false
    private var recoveringPointer = false
    private var restarts: [TimeInterval] = []
    private let control = OSAllocatedUnfairLock(uncheckedState: Control())

    init(service: InputService, config: InputService.MachineConfig, generation: Int) {
        self.service = service
        self.generation = generation
        self.machine = TriggerMachine(chord: config.chord, hotkeys: config.hotkeys,
                                      ringKeyNavigation: config.ringKeyNavigation)
    }

    func prepareTaps() -> Bool {
        guard let keyboard = makePort([.flagsChanged, .keyDown, .keyUp], callback: keyboardTapCallback) else { return false }
        guard let pointer = makePort([.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                      .scrollWheel, .mouseMoved, .leftMouseDragged], callback: pointerTapCallback) else {
            CFMachPortInvalidate(keyboard.tap)
            return false
        }
        keyboardPort = keyboard
        pointerPort = pointer
        return true
    }

    private func makePort(_ types: [CGEventType], callback: CGEventTapCallBack) -> Port? {
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                         options: .defaultTap, eventsOfInterest: mask, callback: callback,
                                         userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return nil }
        CGEvent.tapEnable(tap: tap, enable: false)
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return nil
        }
        return Port(tap: tap, source: source)
    }

    func run() {
        guard let keyboardPort, let pointerPort else { return }
        let runLoop = CFRunLoopGetCurrent()
        for port in [keyboardPort, pointerPort] { CFRunLoopAddSource(runLoop, port.source, .commonModes) }
        let stopped = control.withLockUnchecked { state in
            state.runLoop = runLoop
            return state.stopped
        }
        if !stopped {
            CGEvent.tapEnable(tap: keyboardPort.tap, enable: true)
            CFRunLoopRun()
        }
        control.withLockUnchecked { $0.runLoop = nil; $0.stopped = true }
        for port in [keyboardPort, pointerPort] {
            CGEvent.tapEnable(tap: port.tap, enable: false)
            CFRunLoopRemoveSource(runLoop, port.source, .commonModes)
            CFMachPortInvalidate(port.tap)
        }
        self.keyboardPort = nil
        self.pointerPort = nil
    }

    func stop() {
        let runLoop = control.withLockUnchecked { state -> CFRunLoop? in
            state.stopped = true
            return state.runLoop
        }
        guard let runLoop else { return }
        // A scheduled block also stops a run loop that has not yet entered CFRunLoopRun.
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(CFRunLoopGetCurrent()) }
        CFRunLoopWakeUp(runLoop)
    }

    private func performOnTap(_ block: @escaping @Sendable () -> Void) {
        guard let runLoop = control.withLockUnchecked({ $0.stopped ? nil : $0.runLoop }) else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue, block)
        CFRunLoopWakeUp(runLoop)
    }

    func wakeForAbort() {
        performOnTap { [weak self] in
            guard let self, service.snapshot().abort else { return }
            machine.cancelOpenGesture()
            pointer = nil
            updatePointerPort()
        }
    }

    private func updatePointerPort() {
        guard let port = pointerPort, !recoveringPointer else { return }
        let wanted = machine.needsPointerEvents
        guard wanted != pointerEnabled else { return }
        CGEvent.tapEnable(tap: port.tap, enable: wanted)
        pointerEnabled = wanted
    }

    private func recoverTap(keyboard: Bool) {
        for output in machine.reset(lostKeyboard: keyboard, lostPointer: !keyboard) { service.onOutput(output) }
        pointer = nil
        if keyboard {
            guard !recoveringKeyboard else { return }
            recoveringKeyboard = true
        } else {
            guard !recoveringPointer else { return }
            recoveringPointer = true
            pointerEnabled = false
        }
        updatePointerPort()
        let now = ProcessInfo.processInfo.systemUptime
        restarts.removeAll { now - $0 >= 2 }
        restarts.append(now)
        let delay = restarts.count > 5 ? 2.0 : 0.0
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) { [weak self] in
            let trusted = AXIsProcessTrusted()
            self?.performOnTap { [weak self] in
                guard let self, !control.withLockUnchecked({ $0.stopped }) else { return }
                guard trusted else { service.onPermissionLost?(); return }
                if keyboard {
                    recoveringKeyboard = false
                    if let port = keyboardPort { CGEvent.tapEnable(tap: port.tap, enable: true) }
                } else {
                    recoveringPointer = false
                    updatePointerPort()
                }
            }
        }
    }

    /// Returns true when the event must be suppressed.
    func handle(_ type: CGEventType, _ event: CGEvent, keyboard: Bool = true) -> Bool {
        guard !control.withLockUnchecked({ $0.stopped }) else { return false }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            recoverTap(keyboard: keyboard)
            return false
        }
        let snapshot = service.snapshot()
        if snapshot.abort {
            machine.cancelOpenGesture()
            pointer = nil
        }
        // Do not acknowledge a configuration generation until the old gesture has closed.
        if snapshot.generation != generation, !machine.isOpen {
            let current = service.currentConfig()
            generation = current.generation
            machine.updateConfiguration(chord: current.config.chord, hotkeys: current.config.hotkeys,
                                        ringKeyNavigation: current.config.ringKeyNavigation)
        }
        machine.frontmostExcluded = snapshot.excluded
        let result: TriggerResult
        if type == .flagsChanged {
            result = machine.handleModifierMask(Self.pressedModifierMask(event.flags),
                location: CoordinateSpace.pointFromCG(event.location, primaryHeight: snapshot.primaryHeight))
        } else {
            guard var input = Self.inputEvent(type, event, primaryHeight: snapshot.primaryHeight) else { return false }
            if machine.isOpen, !snapshot.excluded {
                switch input {
                case let .mouseMoved(point):
                    let delta = CGSize(width: event.getDoubleValueField(.mouseEventDeltaX),
                                       height: -event.getDoubleValueField(.mouseEventDeltaY))
                    let raw = event.location
                    let bounds = snapshot.bounds.first {
                        raw.x >= $0.minX && raw.x < $0.maxX && raw.y >= $0.minY && raw.y < $0.maxY
                    }.map { CoordinateSpace.fromAX($0, primaryHeight: snapshot.primaryHeight) } ?? .infinite
                    input = .mouseMoved(pointer?.move(to: point, delta: delta, bounds: bounds) ?? point)
                case let .leftMouseDown(point):
                    input = .leftMouseDown(pointer?.translated(point) ?? point)
                default: break
                }
            }
            result = machine.handle(input)
        }
        if !machine.isOpen { pointer = nil }
        for output in result.outputs {
            if case let .open(origin) = output { pointer = GesturePointer(origin: origin) }
        }
        updatePointerPort()
        for output in result.outputs { service.onOutput(output) }
        return result.suppress
    }

    private static func inputEvent(_ type: CGEventType, _ event: CGEvent, primaryHeight: CGFloat) -> InputEvent? {
        let location = CoordinateSpace.pointFromCG(event.location, primaryHeight: primaryHeight)
        switch type {
        case .keyDown:
            let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            return .keyDown(keyCode: code, modifiers: hotkeyModifiers(event.flags, keyCode: code), location: location,
                            isRepeat: isRepeat)
        case .keyUp:
            return .keyUp(keyCode: UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)))
        case .mouseMoved, .leftMouseDragged:
            return .mouseMoved(location)
        case .leftMouseDown:
            return .leftMouseDown(location)
        case .leftMouseUp:
            return .leftMouseUp(location)
        case .rightMouseDown:
            return .rightMouseDown
        case .rightMouseUp:
            return .rightMouseUp
        case .scrollWheel:
            // Trackpad: point deltas accumulate in the machine; momentum is swallowed but never steps.
            // Mouse wheel: one notch = one step.
            if event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 { return .scroll(deltaY: 0) }
            if event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 {
                return .scroll(deltaY: event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1))
            }
            let notches = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
            return .scroll(deltaY: Double(notches.signum()) * TriggerMachine.scrollStepPoints)
        default:
            return nil
        }
    }

    private static let deviceMasks: [(left: UInt64, right: UInt64, flag: CGEventFlags, leftKey: UInt16, rightKey: UInt16)] = [
        (0x0001, 0x2000, .maskControl, 59, 62),
        (0x0002, 0x0004, .maskShift, 56, 60),
        (0x0020, 0x0040, .maskAlternate, 58, 61),
        (0x0008, 0x0010, .maskCommand, 55, 54),
    ]

    private static func pressedModifierMask(_ flags: CGEventFlags) -> UInt16 {
        var mask: UInt16 = flags.contains(.maskSecondaryFn) ? TriggerMachine.modifierBit(63) : 0
        for entry in deviceMasks {
            let raw = flags.rawValue
            if raw & entry.left != 0 || (raw & entry.right == 0 && flags.contains(entry.flag)) {
                mask |= TriggerMachine.modifierBit(entry.leftKey)
            }
            if raw & entry.right != 0 { mask |= TriggerMachine.modifierBit(entry.rightKey) }
        }
        return mask
    }

    /// Side-agnostic modifier flags for global shortcuts (works on both physical and synthetic/remote keyboards).
    /// Arrow and navigation-cluster keys carry a synthetic Fn flag; dropping it lets ⌃⌥← match exactly.
    static func hotkeyModifiers(_ flags: CGEventFlags, keyCode: UInt16) -> Modifiers {
        var modifiers: Modifiers = []
        if flags.contains(.maskControl) || flags.rawValue & (0x0000_0001 | 0x0000_2000) != 0 { modifiers.insert(.control) }
        if flags.contains(.maskAlternate) || flags.rawValue & (0x0000_0020 | 0x0000_0040) != 0 { modifiers.insert(.option) }
        if flags.contains(.maskCommand) || flags.rawValue & (0x0000_0008 | 0x0000_0010) != 0 { modifiers.insert(.command) }
        if flags.contains(.maskShift) || flags.rawValue & (0x0000_0002 | 0x0000_0004) != 0 { modifiers.insert(.shift) }
        if flags.contains(.maskSecondaryFn) { modifiers.insert(.function) }
        return modifiers.normalized(forKeyCode: keyCode)
    }
}

private func keyboardTapCallback(_: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                                 _ refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    handleTapEvent(type, event, refcon, keyboard: true)
}

private func pointerTapCallback(_: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                                _ refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    handleTapEvent(type, event, refcon, keyboard: false)
}

private func handleTapEvent(_ type: CGEventType, _ event: CGEvent, _ refcon: UnsafeMutableRawPointer?,
                            keyboard: Bool) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let session = Unmanaged<TapSession>.fromOpaque(refcon).takeUnretainedValue()
    return session.handle(type, event, keyboard: keyboard) ? nil : Unmanaged.passUnretained(event)
}
