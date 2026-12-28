import AppKit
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

    fileprivate struct Shared: Sendable {
        var config: MachineConfig
        /// Bumped on every config change so the tap thread can detect it without comparing arrays.
        var generation = 0
        var primaryHeight: CGFloat = 0
        var displayBounds: [CGRect] = []
        /// Frontmost app is on the excluded list: the machine opens no ring and fires no hotkeys.
        var frontmostExcluded = false
        var columnKeys: ColumnKeys?
        var epoch = 0
        var userSessionRevision = 0
        var userSessionActive = true
        var session: TapSession?
    }

    fileprivate static let logger = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "InputService")

    fileprivate let onOutput: @Sendable (TriggerOutput, Int) -> Void
    fileprivate let onPermissionLost: (@Sendable () -> Void)?
    private let shared: OSAllocatedUnfairLock<Shared>

    private let workspaceNotifications: NotificationCenter
    private var sessionObservers: [NSObjectProtocol] = []

    init(chord: TriggerChord, workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter,
         onPermissionLost: (@Sendable () -> Void)? = nil, onSessionChange: (@MainActor () -> Void)? = nil,
         onOutput: @escaping @Sendable (TriggerOutput, Int) -> Void) {
        self.onOutput = onOutput
        self.onPermissionLost = onPermissionLost
        self.workspaceNotifications = workspaceNotifications
        self.shared = OSAllocatedUnfairLock(initialState: Shared(config: MachineConfig(chord: chord)))
        for (name, active) in [(NSWorkspace.sessionDidResignActiveNotification, false),
                               (NSWorkspace.sessionDidBecomeActiveNotification, true)] {
            sessionObservers.append(workspaceNotifications.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in
                guard let self else { return }
                let tap = shared.withLock { state -> TapSession? in
                    state.userSessionActive = active
                    state.userSessionRevision &+= 1
                    state.epoch &+= 1
                    return state.session
                }
                MainActor.assumeIsolated { onSessionChange?() }
                tap?.wakeForAbort()
            })
        }
    }

    deinit { for token in sessionObservers { workspaceNotifications.removeObserver(token) } }

    var inputEpoch: Int { shared.withLock { $0.epoch } }
    var userSessionActive: Bool { shared.withLock { $0.userSessionActive } }

    func updateColumnKeys(_ keys: ColumnKeys) { shared.withLock { $0.columnKeys = keys } }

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
            if cancelSelection { state.epoch &+= 1 }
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
            state.epoch &+= 1
            return state.session
        }
        session?.wakeForAbort()
    }

    fileprivate func snapshot() -> Shared { shared.withLock { $0 } }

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
    private var columnKeys: ColumnKeys?
    private var epoch = 0
    private var userSessionRevision = 0
    private struct Candidate {
        let mask: UInt16
        let origin: CGPoint
        let time: TimeInterval
        var motion: [TriggerOutput] = []
    }
    private var candidate: Candidate?
    private var lastModifierMask: UInt16 = 0
    private var lastModifierFlags: CGEventFlags = []
    private var openRevision = 0
    private var confirmedChord = false
    private var missingPolls = 0
    private let liveModifiers: () -> CGEventFlags
    fileprivate static let settleTime = 0.035
    fileprivate static let modifierPollTime = 0.090

    fileprivate static var timestamp: TimeInterval { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
    private var keyboardPort: Port?
    private var pointerPort: Port?
    private var pointerEnabled = false
    private var recoveringKeyboard = false
    private var recoveringPointer = false
    private var restarts: [TimeInterval] = []
    private let control = OSAllocatedUnfairLock(uncheckedState: Control())

    init(service: InputService, config: InputService.MachineConfig, generation: Int,
         liveModifiers: @escaping () -> CGEventFlags = { CGEventSource.flagsState(.combinedSessionState) }) {
        self.service = service
        self.generation = generation
        self.liveModifiers = liveModifiers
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
            guard let self else { return }
            synchronize(service.snapshot())
            updatePointerPort()
        }
    }

    private func synchronize(_ snapshot: InputService.Shared) {
        if epoch != snapshot.epoch {
            epoch = snapshot.epoch
            candidate = nil
            pointer = nil
            if userSessionRevision != snapshot.userSessionRevision {
                userSessionRevision = snapshot.userSessionRevision
                let outputs = machine.reset()
                lastModifierFlags = liveModifiers()
                lastModifierMask = Self.pressedModifierMask(lastModifierFlags, logicalFallbackEitherSide: true)
                if machine.holdsAnyChordKey(lastModifierMask) { machine.disarm() }
                for output in outputs { service.onOutput(output, epoch) }
            } else {
                machine.cancelOpenGesture()
                if machine.holdsAnyChordKey(lastModifierMask) { machine.disarm() }
            }
        }
        machine.frontmostExcluded = snapshot.frontmostExcluded
        if snapshot.generation != generation, !machine.isOpen {
            if candidate != nil { machine.disarm(); candidate = nil; pointer = nil }
            generation = snapshot.generation
            machine.updateConfiguration(chord: snapshot.config.chord, hotkeys: snapshot.config.hotkeys,
                                        ringKeyNavigation: snapshot.config.ringKeyNavigation)
        }
        if let nextKeys = snapshot.columnKeys, columnKeys != nextKeys {
            columnKeys = nextKeys
            machine.updateColumnKeys(nextKeys)
        }
        if snapshot.frontmostExcluded, candidate != nil {
            machine.disarm()
            candidate = nil
            pointer = nil
        }
    }

    private func updatePointerPort() {
        guard let port = pointerPort, !recoveringPointer else { return }
        let wanted = machine.needsPointerEvents || candidate != nil
        guard wanted != pointerEnabled else { return }
        CGEvent.tapEnable(tap: port.tap, enable: wanted)
        pointerEnabled = wanted
    }

    private func recoverTap(keyboard: Bool) {
        for output in machine.reset(lostKeyboard: keyboard, lostPointer: !keyboard) { service.onOutput(output, epoch) }
        candidate = nil
        pointer = nil
        if keyboard, machine.holdsAnyChordKey(Self.pressedModifierMask(liveModifiers())) { machine.disarm() }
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

    private func after(_ seconds: TimeInterval, perform: @escaping @Sendable (TapSession) -> Void) {
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.performOnTap { [weak self] in if let self { perform(self) } }
        }
    }

    fileprivate func settleCandidate(at time: TimeInterval) {
        synchronize(service.snapshot())
        if let candidate, time >= candidate.time + Self.settleTime {
            let live = Self.pressedModifierMask(liveModifiers())
            if machine.holdsChord(live), live != candidate.mask {
                self.candidate = nil
                pointer = nil
                machine.disarm()
            } else {
                open(candidate)
            }
        }
        updatePointerPort()
    }

    private func open(_ settled: Candidate) {
        candidate = nil
        let result = machine.handleModifierMask(settled.mask, location: settled.origin)
        guard machine.isOpen else { pointer = nil; return }
        if !result.outputs.isEmpty {
            service.onOutput(.open(origin: settled.origin, at: settled.time), epoch)
            for output in settled.motion { service.onOutput(output, epoch) }
        }
        confirmedChord = liveChordIsHeld()
        missingPolls = 0
        openRevision &+= 1
        pollModifiers(revision: openRevision)
    }

    private func pollModifiers(revision: Int) {
        after(Self.modifierPollTime) { tap in
            tap.synchronize(tap.service.snapshot())
            guard tap.machine.isOpen, tap.openRevision == revision else { return }
            tap.checkModifierState()
            if tap.machine.isOpen { tap.pollModifiers(revision: revision) }
            tap.updatePointerPort()
        }
    }

    fileprivate func checkModifierState() {
        guard machine.isOpen else { return }
        if liveChordIsHeld() {
            confirmedChord = true
            missingPolls = 0
        } else if confirmedChord {
            missingPolls += 1
            if missingPolls == 2 { cancelMissedRelease() }
        }
    }

    private func liveChordIsHeld() -> Bool {
        machine.holdsChord(Self.pressedModifierMask(liveModifiers(), logicalFallbackEitherSide: true))
    }

    private func cancelMissedRelease() {
        machine.cancelOpenGesture()
        // Re-arm after an observed full release, or when the remaining modifiers come up.
        lastModifierFlags = liveModifiers()
        lastModifierMask = Self.pressedModifierMask(lastModifierFlags, logicalFallbackEitherSide: true)
        _ = machine.handleModifierMask(lastModifierMask, location: .zero)
        pointer = nil
        service.onOutput(.cancel, epoch)
    }

    /// Returns true when the event must be suppressed.
    func handle(_ type: CGEventType, _ event: CGEvent, keyboard: Bool = true,
                at suppliedTime: TimeInterval? = nil) -> Bool {
        // CGEvent timestamps retain the spacing of movement that arrived between callback turns.
        let received = Self.timestamp
        let eventTime = Double(event.timestamp) / 1e9
        let time = suppliedTime ?? ((0...0.250).contains(received - eventTime) ? eventTime : received)
        guard !control.withLockUnchecked({ $0.stopped }) else { return false }
        let snapshot = service.snapshot()
        synchronize(snapshot)
        defer { updatePointerPort() }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            recoverTap(keyboard: keyboard)
            return false
        }
        guard snapshot.userSessionActive else { return false }
        if let candidate, time >= candidate.time + Self.settleTime { open(candidate) }
        let point = CoordinateSpace.pointFromCG(event.location, primaryHeight: snapshot.primaryHeight)
        if type == .flagsChanged {
            let pressed = Self.pressedModifierMask(event.flags)
            let previous = lastModifierMask
            let previousFlags = lastModifierFlags
            lastModifierMask = pressed
            lastModifierFlags = event.flags
            if let current = candidate, current.mask != pressed {
                if pressed & ~current.mask == 0 {
                    // A clean, short tap/flick still applies on its actual release.
                    open(current)
                } else {
                    candidate = nil
                    pointer = nil
                }
            }
            if machine.canOpen(with: pressed) {
                if candidate == nil {
                    candidate = Candidate(mask: pressed, origin: point, time: time)
                    pointer = GesturePointer(origin: point)
                    after(max(0, time + Self.settleTime - Self.timestamp)) { $0.settleCandidate(at: Self.timestamp) }
                }
                return false
            }
            let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            if machine.isOpen, !machine.holdsChord(pressed), code != 0,
               previous & ~pressed & Self.releaseMask(for: code, previousFlags: previousFlags) == 0 {
                cancelMissedRelease()
                return false
            }
            publish(machine.handleModifierMask(pressed, location: point), at: time)
            return false
        }
        if type == .keyDown, candidate != nil {
            candidate = nil
            pointer = nil
            machine.disarm()
        }
        if machine.isOpen, confirmedChord, [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel].contains(type),
           !machine.holdsChord(Self.pressedModifierMask(event.flags, logicalFallbackEitherSide: true)),
           !liveChordIsHeld() {
            cancelMissedRelease()
        }
        guard let input = Self.inputEvent(type, event, primaryHeight: snapshot.primaryHeight) else { return false }
        if let sample = motionSample(input, event: event, snapshot: snapshot, at: time) {
            if candidate != nil { candidate?.motion.append(sample) }
            else if machine.isOpen, !snapshot.frontmostExcluded { service.onOutput(sample, epoch) }
            else { publish(machine.handle(input), at: time) }
            return false
        }
        let result = machine.handle(input)
        publish(result, at: time)
        return result.suppress
    }

    private func motionSample(_ input: InputEvent, event: CGEvent, snapshot: InputService.Shared,
                              at time: TimeInterval) -> TriggerOutput? {
        guard case let .mouseMoved(point) = input, pointer != nil else { return nil }
        let delta = CGSize(width: event.getDoubleValueField(.mouseEventDeltaX),
                           height: -event.getDoubleValueField(.mouseEventDeltaY))
        let raw = event.location
        let bounds = snapshot.displayBounds.first {
            raw.x >= $0.minX && raw.x < $0.maxX && raw.y >= $0.minY && raw.y < $0.maxY
        }.map { CoordinateSpace.fromAX($0, primaryHeight: snapshot.primaryHeight) } ?? .infinite
        guard let translated = pointer?.move(to: point, delta: delta, bounds: bounds) else { return nil }
        return .move(translated, physical: point, at: time)
    }

    private func publish(_ result: TriggerResult, at time: TimeInterval) {
        if !machine.isOpen, candidate == nil { pointer = nil }
        for output in result.outputs {
            service.onOutput(output == .apply ? .release(at: time) : output, epoch)
        }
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

    private static func pressedModifierMask(_ flags: CGEventFlags, logicalFallbackEitherSide: Bool = false) -> UInt16 {
        var mask: UInt16 = flags.contains(.maskSecondaryFn) ? TriggerMachine.modifierBit(63) : 0
        for entry in deviceMasks {
            let raw = flags.rawValue
            if raw & entry.left != 0 || (raw & entry.right == 0 && flags.contains(entry.flag)) {
                mask |= TriggerMachine.modifierBit(entry.leftKey)
            }
            if raw & entry.right != 0
                || (logicalFallbackEitherSide && raw & (entry.left | entry.right) == 0 && flags.contains(entry.flag)) {
                mask |= TriggerMachine.modifierBit(entry.rightKey)
            }
        }
        return mask
    }

    private static func releaseMask(for code: UInt16, previousFlags: CGEventFlags) -> UInt16 {
        if let entry = deviceMasks.first(where: { $0.leftKey == code || $0.rightKey == code }),
           previousFlags.rawValue & (entry.left | entry.right) == 0 {
            return TriggerMachine.modifierBit(entry.leftKey) | TriggerMachine.modifierBit(entry.rightKey)
        }
        return TriggerMachine.modifierBit(code)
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
