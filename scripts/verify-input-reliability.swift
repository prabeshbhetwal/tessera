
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

    init(height: CGFloat, displayBounds: [CGRect]? = nil) {
        let outputs = InputOutputs()
        self.outputs = outputs
        let service = InputService(chord: .default) { outputs.append($0) }
        service.updatePrimaryHeight(height, bounds: displayBounds)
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
    @discardableResult
    func scroll(_ points: Int32, momentum: Bool = false) -> Bool {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: points, wheel2: 0, wheel3: 0)!
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: Double(points))
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum ? 1 : 0)
        return tap.handle(.scrollWheel, event, keyboard: false)
    }

}

@main private struct VerifyInputReliability {
    static func main() {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        precondition(bounds.width > 144 && bounds.height > 144, "The fixture needs a usable Core Graphics display")
        verifyExclusions(on: bounds)
        verifyEdges(on: bounds)
        verifyAbortAndTopology(on: bounds)
        verifyConfigAndPairing(on: bounds)
        verifyScrollingAndPresentation(on: bounds)
        verifyAdjacentDisplays()
        verifyNativeDisplayCache(on: bounds)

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
