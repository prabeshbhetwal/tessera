import CoreGraphics
import Testing

@testable import TesseraCore

@Suite struct ColumnKeysTests {
    @Test func layoutChangesReplaceOldPositionsEvenWhileTheRingIsOpen() {
        var machine = TriggerMachine(chord: .default, hotkeys: HotkeyBinding.defaults)
        let trigger = TriggerChord.default.keyCodes
        _ = machine.handle(.flagsChanged(pressedModifiers: trigger, location: .zero))
        let swapped = ColumnKeys { code, shift in
            if code == 33, shift { return "=" }
            if code == 41, !shift { return "−" }
            return nil
        }
        machine.updateColumnKeys(swapped)
        #expect(machine.handle(.keyDown(keyCode: 33, modifiers: .shift, location: .zero, isRepeat: true))
            == TriggerResult(outputs: [.nav(.columnsPlus)], suppress: true))
        #expect(machine.handle(.keyDown(keyCode: 41, modifiers: [], location: .zero))
            == TriggerResult(outputs: [.nav(.columnsMinus)], suppress: true))
        #expect(machine.handle(.keyDown(keyCode: 69, modifiers: [], location: .zero))
            == TriggerResult(outputs: [.nav(.columnsPlus)], suppress: true))
        #expect(machine.handle(.keyDown(keyCode: 24, modifiers: [], location: .zero))
            == TriggerResult(outputs: [.cancel], suppress: false))
        let defaults: Modifiers = [.control, .option]
        #expect(machine.handle(.keyDown(keyCode: 33, modifiers: defaults.union(.shift), location: .zero)).outputs
            == [.command(.columns(.delta(1), display: .current))])
        #expect(machine.handle(.keyDown(keyCode: 78, modifiers: defaults, location: .zero)).outputs
            == [.command(.columns(.delta(-1), display: .current))])
    }

    @Test(arguments: [nil, "=", "−"] as [String?])
    func keepsTheDefaultKeyPositionForEachMissingSymbol(existingSymbol: String?) {
        let keys = ColumnKeys { code, shift in code == 43 && !shift ? existingSymbol : nil }
        var machine = TriggerMachine(chord: .default, hotkeys: HotkeyBinding.defaults)
        machine.updateColumnKeys(keys)
        for (code, nav, step) in [
            (existingSymbol == "=" ? UInt16(43) : 24, NavKey.columnsPlus, 1),
            (existingSymbol == "−" ? UInt16(43) : 27, NavKey.columnsMinus, -1)
        ] {
            let command = machine.handle(.keyDown(keyCode: code, modifiers: [.control, .option], location: .zero))
            #expect(command.outputs == [.command(.columns(.delta(step), display: .current))])
            _ = machine.handle(.keyUp(keyCode: code))
            _ = machine.handle(.flagsChanged(pressedModifiers: TriggerChord.default.keyCodes, location: .zero))
            let navigation = machine.handle(.keyDown(keyCode: code, modifiers: [], location: .zero))
            #expect(navigation.outputs == [.nav(nav)])
            _ = machine.handle(.flagsChanged(pressedModifiers: [], location: .zero))
        }
    }

    @Test func plainNumberPositionsKeepTheirNavigationAndDefaultShortcuts() {
        let keys = ColumnKeys { code, shift in
            switch (code, shift) {
            case (19, false), (22, false): "−"
            case (28, false), (19, true): "="
            default: nil
            }
        }
        var machine = TriggerMachine(chord: .default, hotkeys: HotkeyBinding.defaults)
        machine.updateColumnKeys(keys)
        let digits: [(UInt16, Int)] = [(19, 2), (22, 6), (28, 8)]
        for (code, digit) in digits {
            let result = machine.handle(.keyDown(keyCode: code, modifiers: [.control, .option], location: .zero))
            #expect(result.outputs == [.command(.apply(.span(columns: digit...digit, band: .full), display: .current))])
        }
        _ = machine.handle(.flagsChanged(pressedModifiers: TriggerChord.default.keyCodes, location: .zero))
        for (code, digit) in digits {
            let result = machine.handle(.keyDown(keyCode: code, modifiers: [], location: .zero))
            #expect(result.outputs == [.nav(.column(digit))])
        }
        let shiftedSymbol = machine.handle(.keyDown(keyCode: 19, modifiers: .shift, location: .zero))
        #expect(shiftedSymbol.outputs == [.nav(.columnsPlus)])
        let fallback = machine.handle(.keyDown(keyCode: 27, modifiers: [], location: .zero))
        #expect(fallback.outputs == [.nav(.columnsMinus)])
    }

    @Test(arguments: [UInt16(66), 70, 72, 77])
    func aPhantomSymbolOnANonTypingKeyKeepsTheTypingFallback(keyCode: UInt16) {
        let keys = ColumnKeys { code, shift in
            guard code == keyCode else { return nil }
            return shift ? "−" : "="
        }
        #expect(keys.more.map(\.keyCode) == [24, 69, 81])
        #expect(keys.fewer.map(\.keyCode) == [27, 78])
    }

    @Test func recordedCustomColumnShortcutStaysOnItsSavedKey() {
        let binding = HotkeyBinding(id: "columns-plus", hotkey: Hotkey(keyCode: 44, modifiers: [.command]),
                                   command: .columns(.delta(1), display: .current))
        let layout = ColumnKeys { _, _ in nil }
        #expect(layout.bindings(for: binding) == [binding])
    }
}
