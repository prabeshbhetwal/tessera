import CoreGraphics

/// Input as seen by the event tap. Locations are AppKit global coordinates.
/// `pressedModifiers` holds device-specific modifier keycodes (54/55 Cmd, 56/60 Shift,
/// 58/61 Option, 59/62 Control, 63 Fn), computed by InputService.
public enum InputEvent: Sendable, Equatable {
    case flagsChanged(pressedModifiers: Set<UInt16>, location: CGPoint)
    /// `modifiers` are side-agnostic, derived from the device modifier keycodes held at the time.
    case keyDown(keyCode: UInt16, modifiers: Modifiers, location: CGPoint, isRepeat: Bool = false)
    /// Lets the machine swallow the key-up of every key-down it swallowed.
    case keyUp(keyCode: UInt16)
    case mouseMoved(CGPoint)
    case leftMouseDown(CGPoint)
    case leftMouseUp(CGPoint)
    /// Cancels an open ring.
    case rightMouseDown
    case rightMouseUp
    /// Point delta. InputService maps one mouse-wheel notch to `TriggerMachine.scrollStepPoints`
    /// and drops trackpad momentum to 0.
    case scroll(deltaY: Double)
}

public enum TriggerOutput: Sendable, Equatable {
    case open(origin: CGPoint)
    case move(CGPoint)
    case anchor(CGPoint)
    case step(Int)
    case apply
    case cancel
    /// M2: a navigation key while the ring is open.
    case nav(NavKey)
    /// M2: a matched hotkey (ring closed, or ring cancelled by it).
    case command(Command)
}

public struct TriggerResult: Equatable, Sendable {
    public let outputs: [TriggerOutput]
    /// True when the event tap must swallow the event.
    public let suppress: Bool

    public init(outputs: [TriggerOutput], suppress: Bool) {
        self.outputs = outputs
        self.suppress = suppress
    }

    static let ignored = TriggerResult(outputs: [], suppress: false)
}

/// Chord-held state machine. A value type confined to the event-tap thread, which owns it so
/// it can decide synchronously whether to suppress an event (spec §5.3).
public struct TriggerMachine: Sendable {
    /// Accumulated scroll distance that changes the column count by one.
    public static let scrollStepPoints: Double = 60

    private var chord: Set<UInt16>
    private var hotkeys: HotkeyTable
    private var ringKeyNavigation: Bool
    private var armed = true
    public private(set) var isOpen = false
    private var scrollAccumulator: Double = 0
    private var swallowNextMouseUp = false
    private var swallowNextRightMouseUp = false
    /// Key codes whose key-down was swallowed and whose key-up hasn't arrived yet.
    private var swallowedKeys: Set<UInt16> = []
    /// Set by the owner (event tap) while the frontmost app is excluded: no ring, no hotkeys.
    public var frontmostExcluded = false

    /// When ring navigation is off, Escape and configured hotkeys still work. Other keys cancel and pass through.
    public init(chord: TriggerChord, hotkeys: [HotkeyBinding] = [], ringKeyNavigation: Bool = true) {
        self.chord = chord.keyCodes
        self.hotkeys = HotkeyTable(hotkeys)
        self.ringKeyNavigation = ringKeyNavigation
    }

    /// The tap applies new settings while closed. Releases already intercepted belong to the same tap lifetime.
    public mutating func updateConfiguration(chord: TriggerChord, hotkeys: [HotkeyBinding], ringKeyNavigation: Bool) {
        guard !isOpen else { return }
        self.chord = chord.keyCodes
        self.hotkeys = HotkeyTable(hotkeys)
        self.ringKeyNavigation = ringKeyNavigation
    }

    /// Main has already hidden the Ring. Retain the release pairs and wait for the held chord to be released.
    public mutating func cancelOpenGesture() {
        isOpen = false
        scrollAccumulator = 0
    }

    public mutating func handle(_ e: InputEvent) -> TriggerResult {
        // Pass new input to the excluded app but still pair releases the tap previously swallowed.
        if isOpen, frontmostExcluded {
            isOpen = false
            let result = handleEvent(e)
            return TriggerResult(outputs: [.cancel] + result.outputs, suppress: result.suppress)
        }
        return handleEvent(e)
    }

    private mutating func handleEvent(_ e: InputEvent) -> TriggerResult {
        switch e {
        case .flagsChanged(let pressed, let location):
            return flagsChanged(pressed, location)
        case .keyDown(let keyCode, let modifiers, _, let isRepeat):
            let result = keyDown(keyCode, modifiers, isRepeat: isRepeat)
            if result.suppress { swallowedKeys.insert(keyCode) }
            return result
        case .keyUp(let keyCode):
            guard swallowedKeys.remove(keyCode) != nil else { return .ignored }
            return TriggerResult(outputs: [], suppress: true)
        case .mouseMoved(let p):
            return isOpen ? TriggerResult(outputs: [.move(p)], suppress: false) : .ignored
        case .leftMouseDown(let p):
            guard isOpen else { return .ignored }
            swallowNextMouseUp = true
            return TriggerResult(outputs: [.anchor(p)], suppress: true)
        case .leftMouseUp:
            // Pair every swallowed mouse-down with a swallowed mouse-up, even if the ring closed in between.
            // Pass through an up whose down the app saw, such as a title bar held before the chord.
            guard swallowNextMouseUp else { return .ignored }
            swallowNextMouseUp = false
            return TriggerResult(outputs: [], suppress: true)
        case .rightMouseDown:
            guard isOpen else { return .ignored }
            isOpen = false
            swallowNextRightMouseUp = true
            return TriggerResult(outputs: [.cancel], suppress: true)
        case .rightMouseUp:
            guard swallowNextRightMouseUp else { return .ignored }
            swallowNextRightMouseUp = false
            return TriggerResult(outputs: [], suppress: true)
        case .scroll(let deltaY):
            guard isOpen else { return .ignored }
            // Swallow every scroll while open (incl. zero/momentum) so the window below never scrolls.
            if deltaY != 0, (scrollAccumulator > 0 && deltaY < 0) || (scrollAccumulator < 0 && deltaY > 0) {
                scrollAccumulator = 0
            }
            scrollAccumulator += deltaY
            guard abs(scrollAccumulator) >= Self.scrollStepPoints else { return TriggerResult(outputs: [], suppress: true) }
            let step = scrollAccumulator > 0 ? 1 : -1
            scrollAccumulator = scrollAccumulator.truncatingRemainder(dividingBy: Self.scrollStepPoints)
            return TriggerResult(outputs: [.step(step)], suppress: true)
        }
    }

    /// Called when the system disabled the tap: key-ups may have been lost, so close without applying.
    /// Pending swallows are dropped too, or a stale entry would eat the next key-up of that key.
    public mutating func reset() -> [TriggerOutput] {
        let wasOpen = isOpen
        isOpen = false
        armed = true
        scrollAccumulator = 0
        swallowedKeys = []
        swallowNextMouseUp = false
        // The matching right-up may have been lost; never swallow an unrelated one later.
        swallowNextRightMouseUp = false
        return wasOpen ? [.cancel] : []
    }

    private mutating func keyDown(_ keyCode: UInt16, _ modifiers: Modifiers, isRepeat: Bool) -> TriggerResult {
        // Autorepeat never re-fires a command, apply or cancel; it only keeps swallowing what was swallowed.
        // Movement keys (arrows, digits, Tab, =/-) may repeat while the ring is open.
        if isRepeat, !(isOpen && ringKeyNavigation && Self.repeatableNavKeyCodes.contains(keyCode)) {
            return swallowedKeys.contains(keyCode) ? TriggerResult(outputs: [], suppress: true) : .ignored
        }
        guard isOpen else {
            guard !frontmostExcluded,
                  let command = hotkeys.match(keyCode: keyCode, modifiers: modifiers) else { return .ignored }
            return TriggerResult(outputs: [.command(command)], suppress: true)
        }
        if keyCode == KeyCodes.escape {
            isOpen = false
            return TriggerResult(outputs: [.cancel], suppress: true)
        }
        if ringKeyNavigation {
            // A chord that includes Shift always reports Shift, so it can't also mean "extend".
            let shift = modifiers.contains(.shift) && chord.isDisjoint(with: [56, 60])
            if let nav = Self.navKey(keyCode, shift: shift) {
                if nav == .apply { isOpen = false }
                return TriggerResult(outputs: [.nav(nav)], suppress: true)
            }
        }
        if let command = hotkeys.match(keyCode: keyCode, modifiers: modifiers) {
            isOpen = false
            return TriggerResult(outputs: [.cancel, .command(command)], suppress: true)
        }
        isOpen = false
        return TriggerResult(outputs: [.cancel], suppress: false)
    }

    /// ANSI key codes: arrows, 1-9, `=`, `-`, Tab, Return and keypad Enter.
    private static func navKey(_ keyCode: UInt16, shift: Bool) -> NavKey? {
        switch keyCode {
        case 123: shift ? .extendLeft : .left
        case 124: shift ? .extendRight : .right
        case 126: shift ? .extendUp : .bandUp
        case 125: shift ? .extendDown : .bandDown
        case 24: .columnsPlus
        case 27: .columnsMinus
        case 48: shift ? .previousDisplay : .nextDisplay
        case 36, 76: .apply
        default: KeyCodes.digits.firstIndex(of: keyCode).map { .column($0 + 1) }
        }
    }

    private static let repeatableNavKeyCodes: Set<UInt16> = Set(KeyCodes.digits).union([123, 124, 125, 126, 24, 27, 48])

    static func interceptsWhileOpen(_ keyCode: UInt16, ringKeyNavigation: Bool) -> Bool {
        keyCode == KeyCodes.escape || (ringKeyNavigation && navKey(keyCode, shift: false) != nil)
    }

    private mutating func flagsChanged(_ pressed: Set<UInt16>, _ location: CGPoint) -> TriggerResult {
        var outputs: [TriggerOutput] = []
        let held = chord.intersection(pressed)

        if isOpen {
            if held.count < chord.count {
                isOpen = false
                outputs.append(.apply)
            }
        } else if armed, !frontmostExcluded, !chord.isEmpty, held.count == chord.count {
            isOpen = true
            armed = false
            scrollAccumulator = 0
            outputs.append(.open(origin: location))
        }

        // Re-arm only once every chord key is up (also covers apply + full release in one event).
        if held.isEmpty { armed = true }
        return TriggerResult(outputs: outputs, suppress: false)
    }
}
