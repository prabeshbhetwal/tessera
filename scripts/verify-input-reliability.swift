
// Appended to the unchanged InputService source. Events are values sent straight to TapSession.handle.
private final class InputOutputs: Sendable {
    private let values = OSAllocatedUnfairLock(initialState: [TriggerOutput]())
    func append(_ output: TriggerOutput) { values.withLock { $0.append(output) } }
    func take() -> [TriggerOutput] { values.withLock { value in defer { value.removeAll() }; return value } }
}

private struct InputFixture {
    let service: InputService
    let tap: TapSession
    private let outputs: InputOutputs

    // Native CG flags include the physical side bits as well as the side-agnostic modifier flags.
    static let chordFlags = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue
        | CGEventFlags.maskCommand.rawValue | 0x0001 | 0x0020 | 0x0008)
    static let hotkeyFlags = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue
        | 0x0001 | 0x0020)
    static let undo = HotkeyBinding(id: "undo", hotkey: Hotkey(keyCode: 6, modifiers: [.control, .option]), command: .undo)

    init(height: CGFloat) {
        let outputs = InputOutputs()
        self.outputs = outputs
        let service = InputService(chord: .default) { outputs.append($0) }
        service.updatePrimaryHeight(height)
        let (config, generation) = service.currentConfig()
        self.tap = TapSession(service: service, config: config, generation: generation)
        self.service = service
    }

    func verify(_ expected: [TriggerOutput], _ description: String) {
        let emitted = outputs.take()
        precondition(emitted == expected, "\(description) expected \(expected) but received \(emitted)")
    }

    func modifiers(_ flags: CGEventFlags, at point: CGPoint) {
        let event = CGEvent(source: nil)!
        event.flags = flags
        event.location = point
        precondition(!tap.handle(.flagsChanged, event), "modifier events must pass through")
    }

    @discardableResult
    func key(_ code: CGKeyCode, down: Bool = true, flags: CGEventFlags = []) -> Bool {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        event.flags = flags
        return tap.handle(down ? .keyDown : .keyUp, event)
    }

    @discardableResult
    func mouse(_ type: CGEventType, at point: CGPoint, delta: CGSize = .zero) -> Bool {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!
        event.setDoubleValueField(.mouseEventDeltaX, value: delta.width)
        event.setDoubleValueField(.mouseEventDeltaY, value: delta.height)
        return tap.handle(type, event)
    }
}

@main private struct VerifyInputReliability {
    static func main() {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        precondition(bounds.width > 144 && bounds.height > 144, "The fixture needs a usable Core Graphics display")
        verifyExclusions(on: bounds)
        verifyEdges(on: bounds)
        verifyAbortAndTopology(on: bounds)
    }

    private static func verifyExclusions(on bounds: CGRect) {
        let fixture = InputFixture(height: bounds.height)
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
        let fixture = InputFixture(height: bounds.height)
        let left = CGPoint(x: bounds.minX, y: bounds.midY)
        let leftOrigin = CoordinateSpace.pointFromCG(left, primaryHeight: bounds.height)
        fixture.modifiers(InputFixture.chordFlags, at: left)
        fixture.verify([.open(origin: leftOrigin)], "Left-edge Ring origin")
        precondition(!fixture.mouse(.mouseMoved, at: left, delta: CGSize(width: -50, height: 0)))
        precondition(fixture.mouse(.leftMouseDown, at: left))
        let translatedLeft = CGPoint(x: leftOrigin.x - 50, y: leftOrigin.y)
        fixture.verify([.move(translatedLeft), .anchor(translatedLeft)], "Clipped move and click must use the same virtual location")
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
        print("PASS native edge movement is reversible, with matching click translation and correct vertical sign")
    }

    private static func verifyAbortAndTopology(on bounds: CGRect) {
        let fixture = InputFixture(height: bounds.height)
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
        fixture.service.updatePrimaryHeight(height, cancelSelection: true)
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
