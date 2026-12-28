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
    case open(origin: CGPoint, at: Double = 0)
    case move(CGPoint, physical: CGPoint? = nil, at: Double = 0)
    case anchor(CGPoint)
    case step(Int)
    case apply
    /// Native chord release, timestamped in the same clock as pointer motion.
    case release(at: Double)
    case cancel
    /// M2: a navigation key while the ring is open.
    case nav(NavKey)
    /// M2: a matched hotkey (ring closed, or ring cancelled by it).
    case command(Command)
}

extension TriggerOutput {
    /// Track every motion sample, while skipping intermediate presentations in the same batch.
    public func canSkipPresentation(before next: Self) -> Bool {
        if case .move = self, case .move = next { return true }
        return false
    }
}

extension Array where Element == TriggerOutput {
    public func presentsOutput(at index: Index) -> Bool {
        index + 1 == endIndex || !self[index].canSkipPresentation(before: self[index + 1])
    }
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

    public static let maximumScrollSteps = 12

    private var chord: Set<UInt16>
    private var chordMask: UInt16
    private var bindings: [HotkeyBinding]
    private var hotkeys: HotkeyTable
    private var columnKeys: ColumnKeys = .ansi
    private var ringKeyNavigation: Bool
    private var armed = true
    public private(set) var isOpen = false
    private var scrollAccumulator: Double = 0
    private var swallowNextMouseUp = false
    private var swallowNextRightMouseUp = false
    public var needsPointerEvents: Bool { isOpen || swallowNextMouseUp || swallowNextRightMouseUp }
    /// Key codes whose key-down was swallowed and whose key-up hasn't arrived yet.
    private var swallowedKeys: Set<UInt16> = []
    /// Set by the owner (event tap) while the frontmost app is excluded: no ring, no hotkeys.
    public var frontmostExcluded = false

    /// When ring navigation is off, Escape and configured hotkeys still work. Other keys cancel and pass through.
    public init(chord: TriggerChord, hotkeys: [HotkeyBinding] = [], ringKeyNavigation: Bool = true) {
        self.chord = chord.keyCodes
        self.chordMask = chord.keyCodes.reduce(0) { $0 | Self.modifierBit($1) }
        self.bindings = hotkeys
        self.hotkeys = HotkeyTable(hotkeys.flatMap { ColumnKeys.ansi.bindings(for: $0) })
        self.ringKeyNavigation = ringKeyNavigation
    }

    /// The tap applies new settings while closed. Releases already intercepted belong to the same tap lifetime.
    public mutating func updateConfiguration(chord: TriggerChord, hotkeys: [HotkeyBinding], ringKeyNavigation: Bool) {
        guard !isOpen else { return }
        self.chord = chord.keyCodes
        self.chordMask = chord.keyCodes.reduce(0) { $0 | Self.modifierBit($1) }
        self.bindings = hotkeys
        self.hotkeys = HotkeyTable(hotkeys.flatMap { columnKeys.bindings(for: $0) })
        self.ringKeyNavigation = ringKeyNavigation
    }

    public mutating func updateColumnKeys(_ keys: ColumnKeys) {
        guard columnKeys != keys else { return }
        columnKeys = keys
        hotkeys = HotkeyTable(bindings.flatMap { keys.bindings(for: $0) })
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
            guard deltaY.isFinite else { return TriggerResult(outputs: [], suppress: true) }
            scrollAccumulator += deltaY
            guard abs(scrollAccumulator) >= Self.scrollStepPoints else { return TriggerResult(outputs: [], suppress: true) }
            let fullSteps = (scrollAccumulator / Self.scrollStepPoints).rounded(.towardZero)
            let bound = Double(Self.maximumScrollSteps)
            let step = Int(min(bound, max(-bound, fullSteps)))
            scrollAccumulator = scrollAccumulator.truncatingRemainder(dividingBy: Self.scrollStepPoints)
            return TriggerResult(outputs: [.step(step)], suppress: true)
        }
    }

    /// Called when the system disabled the tap: key-ups may have been lost, so close without applying.
    /// Pending swallows are dropped too, or a stale entry would eat the next key-up of that key.
    public mutating func reset(lostKeyboard: Bool = true, lostPointer: Bool = true) -> [TriggerOutput] {
        let wasOpen = isOpen
        isOpen = false
        scrollAccumulator = 0
        if lostKeyboard {
            armed = true
            swallowedKeys.removeAll()
        }
        if lostPointer {
            swallowNextMouseUp = false
            swallowNextRightMouseUp = false
        }
        return wasOpen ? [.cancel] : []
    }

    private mutating func keyDown(_ keyCode: UInt16, _ modifiers: Modifiers, isRepeat: Bool) -> TriggerResult {
        // A chord that includes Shift can't use it to extend selections. A layout can still need it for = or −.
        let shift = modifiers.contains(.shift)
        let extraShift = shift && chord.isDisjoint(with: [56, 60])
        let columnShift = shift && (extraShift || !KeyCodes.digits.contains(keyCode))
        let nav = isOpen && ringKeyNavigation
            ? columnKeys.navigation(for: keyCode, shift: columnShift) ?? Self.navKey(keyCode, shift: extraShift)
            : nil
        // Autorepeat only keeps swallowing a prior interception or repeats navigation.
        if isRepeat, nav == nil || nav == .apply {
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
        if let nav {
            if nav == .apply { isOpen = false }
            return TriggerResult(outputs: [.nav(nav)], suppress: true)
        }
        if let command = hotkeys.match(keyCode: keyCode, modifiers: modifiers) {
            isOpen = false
            return TriggerResult(outputs: [.cancel, .command(command)], suppress: true)
        }
        isOpen = false
        return TriggerResult(outputs: [.cancel], suppress: false)
    }

    /// Non-column-count navigation keys.
    private static func navKey(_ keyCode: UInt16, shift: Bool) -> NavKey? {
        switch keyCode {
        case 123: shift ? .extendLeft : .left
        case 124: shift ? .extendRight : .right
        case 126: shift ? .extendUp : .bandUp
        case 125: shift ? .extendDown : .bandDown
        case 48: shift ? .previousDisplay : .nextDisplay
        case 36, 76: .apply
        default: KeyCodes.digits.firstIndex(of: keyCode).map { .column($0 + 1) }
        }
    }

    static func interceptsWhileOpen(_ keyCode: UInt16, ringKeyNavigation: Bool, shift: Bool,
                                    columnKeys: ColumnKeys) -> Bool {
        keyCode == KeyCodes.escape || (ringKeyNavigation
            && (navKey(keyCode, shift: shift) != nil || columnKeys.navigation(for: keyCode, shift: shift) != nil))
    }

    private mutating func flagsChanged(_ pressed: Set<UInt16>, _ location: CGPoint) -> TriggerResult {
        handleModifierMask(pressed.reduce(0) { $0 | Self.modifierBit($1) }, location: location)
    }

    public func canOpen(with pressed: UInt16) -> Bool {
        armed && !isOpen && !frontmostExcluded && chordMask != 0
            && chordMask.nonzeroBitCount == chord.count && pressed == chordMask
    }

    public func holdsChord(_ pressed: UInt16) -> Bool {
        chordMask != 0 && pressed & chordMask == chordMask
    }

    public func holdsAnyChordKey(_ pressed: UInt16) -> Bool { pressed & chordMask != 0 }

    public mutating func disarm() { armed = false }

    public static func modifierBit(_ keyCode: UInt16) -> UInt16 {
        guard (54...63).contains(keyCode) else { return 0 }
        return 1 << (keyCode - 54)
    }

    /// Native modifier events use a value mask to avoid building a set for each change.
    public mutating func handleModifierMask(_ pressed: UInt16, location: CGPoint) -> TriggerResult {
        if !holdsAnyChordKey(pressed) { armed = true }
        if isOpen, frontmostExcluded {
            cancelOpenGesture()
            return TriggerResult(outputs: [.cancel], suppress: false)
        }
        if isOpen, !holdsChord(pressed) {
            isOpen = false
            return TriggerResult(outputs: [.apply], suppress: false)
        }
        if canOpen(with: pressed) {
            isOpen = true
            armed = false
            scrollAccumulator = 0
            return TriggerResult(outputs: [.open(origin: location)], suppress: false)
        }
        // A larger chord must fully release before its trigger subset can open.
        if holdsAnyChordKey(pressed), pressed & ~chordMask != 0, !isOpen { armed = false }
        return .ignored
    }
}
