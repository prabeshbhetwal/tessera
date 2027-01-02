import ApplicationServices
import CoreGraphics
import Foundation
import TesseraCore

extension TapSession {
    static let settleTime = 0.035
    static let modifierPollTime = 0.090

    static var timestamp: TimeInterval { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    private func after(_ seconds: TimeInterval, perform: @escaping @Sendable (TapSession) -> Void) {
        if let scheduleTimer {
            scheduleTimer(seconds) { [weak self] in if let self { perform(self) } }
            return
        }
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.performOnTap { [weak self] in if let self { perform(self) } }
        }
    }

    func settleCandidate(at time: TimeInterval) {
        synchronize(service.snapshot())
        advanceCandidate(at: time)
        updatePointerPort()
    }

    private func advanceCandidate(at time: TimeInterval) {
        guard let candidate, time >= candidate.time + Self.settleTime else { return }
        let flags = liveModifiers()
        let liveEither = Self.pressedModifierMask(flags, logicalFallbackEitherSide: true)
        let chordStillHeld = machine.holdsChord(liveEither)
        let hasDeviceBits = Self.deviceMasks.contains { flags.rawValue & ($0.left | $0.right) != 0 }
        let extraModifierPressed = if hasDeviceBits {
            Self.pressedModifierMask(flags) != candidate.mask && machine.holdsChord(Self.pressedModifierMask(flags))
        } else {
            chordStillHeld && (liveEither & ~Self.eitherSideEquivalent(of: candidate.mask)) != 0
        }
        if extraModifierPressed || (candidate.expectsLiveChord && !chordStillHeld) {
            self.candidate = nil
            pointer = nil
            if machine.holdsAnyChordKey(liveEither) { machine.disarm() }
        } else {
            open(candidate)
        }
    }

    /// Expands each side-specific modifier bit in `mask` to both sides of its modifier family for logical-only comparisons.
    private static func eitherSideEquivalent(of mask: UInt16) -> UInt16 {
        var expanded = mask
        for entry in deviceMasks {
            let left = TriggerMachine.modifierBit(entry.leftKey)
            let right = TriggerMachine.modifierBit(entry.rightKey)
            if mask & (left | right) != 0 { expanded |= left | right }
        }
        return expanded
    }

    private func open(_ settled: Candidate) {
        candidate = nil
        let result = machine.handleModifierMask(settled.mask, location: settled.origin)
        guard machine.isOpen else { pointer = nil; return }
        if !result.outputs.isEmpty {
            service.onOutput(.open(origin: settled.origin, at: settled.time), epoch)
            for output in settled.motion { service.onOutput(output, epoch) }
        }
        confirmedChord = settled.expectsLiveChord || liveChordIsHeld()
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

    func checkModifierState() {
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
        let time = suppliedTime ?? EventTime.seconds(event.timestamp, now: received, age: 0...0.250) ?? received
        guard !isStopped else { return false }
        let snapshot = service.snapshot()
        synchronize(snapshot)
        defer { updatePointerPort() }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Ignore the disable notification macOS sends when Tessera itself turns the pointer tap off while idle.
            if !keyboard && type == .tapDisabledByUserInput && !pointerEnabled { return false }
            recoverTap(keyboard: keyboard)
            return false
        }
        guard snapshot.userSessionActive else { return false }
        let point = CoordinateSpace.pointFromCG(event.location, primaryHeight: snapshot.primaryHeight)
        if type == .flagsChanged {
            let pressed = Self.pressedModifierMask(event.flags)
            let previous = lastModifierMask
            let previousFlags = lastModifierFlags
            lastModifierMask = pressed
            lastModifierFlags = event.flags
            let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            let isRelease = code == 0 || previous & ~pressed & Self.releaseMask(for: code, previousFlags: previousFlags) != 0
            if let current = candidate, isRelease, pressed != current.mask, pressed & ~current.mask == 0 {
                // A delivered release can arrive before the timer runs, even after its deadline.
                open(current)
            } else {
                advanceCandidate(at: time)
                if let current = candidate, current.mask != pressed {
                    candidate = nil
                    pointer = nil
                }
            }
            if machine.canOpen(with: pressed) {
                if candidate == nil {
                    // Never hijack an active mouse drag (e.g. Option-dragging to copy a file).
                    if isMouseButtonDown() {
                        machine.disarm()
                        return false
                    }
                    // A logical-only keyboard may not publish live flags. Device side bits or a
                    // matching Quartz snapshot establish that this candidate should have live state.
                    let fromDevice = Self.deviceMasks.contains { event.flags.rawValue & ($0.left | $0.right) != 0 }
                    candidate = Candidate(mask: pressed, origin: point, time: time,
                                          expectsLiveChord: fromDevice || liveChordIsHeld())
                    pointer = GesturePointer(origin: point)
                    after(max(0, time + Self.settleTime - Self.timestamp)) { $0.settleCandidate(at: Self.timestamp) }
                }
                return false
            }
            if machine.isOpen, !machine.holdsChord(pressed), !isRelease {
                cancelMissedRelease()
                return false
            }
            publish(machine.handleModifierMask(pressed, location: point), at: time)
            return false
        }
        advanceCandidate(at: time)
        if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == Int64(KeyCodes.escape) { service.onEscape?() }
        if candidate != nil, [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel, .leftMouseDragged].contains(type) {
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
        let cgDisplay = snapshot.displayBounds.first {
            raw.x >= $0.minX && raw.x < $0.maxX && raw.y >= $0.minY && raw.y < $0.maxY
        } ?? snapshot.displayBounds.first {
            raw.x >= $0.minX && raw.x <= $0.maxX && raw.y >= $0.minY && raw.y <= $0.maxY
        }
        let bounds = cgDisplay.map { CoordinateSpace.fromAX($0, primaryHeight: snapshot.primaryHeight) } ?? .infinite
        let openEdges = cgDisplay.map { Self.sharedEdges(of: $0, at: raw, in: snapshot.displayBounds) } ?? []
        guard let translated = pointer?.move(to: point, delta: delta, bounds: bounds, openEdges: openEdges) else { return nil }
        return .move(translated, physical: point, at: time)
    }

    /// Edges shared with an adjacent display (mapped from CG y-down into AppKit y-up) so crossing a seam never adds edge offset.
    static func sharedEdges(of rect: CGRect, at point: CGPoint, in displays: [CGRect]) -> GesturePointer.OpenEdges {
        var open: GesturePointer.OpenEdges = []
        for other in displays where other != rect {
            let overlapsY = point.y >= max(rect.minY, other.minY) && point.y < min(rect.maxY, other.maxY)
            let overlapsX = point.x >= max(rect.minX, other.minX) && point.x < min(rect.maxX, other.maxX)
            if overlapsY, abs(other.maxX - rect.minX) <= 1 { open.insert(.minX) }
            if overlapsY, abs(other.minX - rect.maxX) <= 1 { open.insert(.maxX) }
            // CG minY is top = AppKit maxY; CG maxY is bottom = AppKit minY.
            if overlapsX, abs(other.maxY - rect.minY) <= 1 { open.insert(.maxY) }
            if overlapsX, abs(other.minY - rect.maxY) <= 1 { open.insert(.minY) }
        }
        return open
    }

    private func publish(_ result: TriggerResult, at time: TimeInterval) {
        if !machine.isOpen, candidate == nil { pointer = nil }
        for output in result.outputs {
            service.onOutput(output == .apply ? .release(at: time) : output, epoch)
        }
    }

    private static let deviceMasks: [(left: UInt64, right: UInt64, flag: CGEventFlags, leftKey: UInt16, rightKey: UInt16)] = [
        (0x0001, 0x2000, .maskControl, 59, 62),
        (0x0002, 0x0004, .maskShift, 56, 60),
        (0x0020, 0x0040, .maskAlternate, 58, 61),
        (0x0008, 0x0010, .maskCommand, 55, 54),
    ]

    static func pressedModifierMask(_ flags: CGEventFlags, logicalFallbackEitherSide: Bool = false) -> UInt16 {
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

}
