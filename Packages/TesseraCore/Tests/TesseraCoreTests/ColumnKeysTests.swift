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

    @Test func recordedCustomColumnShortcutStaysOnItsSavedKey() {
        let binding = HotkeyBinding(id: "columns-plus", hotkey: Hotkey(keyCode: 44, modifiers: [.command]),
                                   command: .columns(.delta(1), display: .current))
        let layout = ColumnKeys { _, _ in nil }
        #expect(layout.bindings(for: binding) == [binding])
    }
}
