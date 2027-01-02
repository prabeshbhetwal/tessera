/// Character keys in the current layout, plus dedicated keypad keys. Stored shortcuts use key codes.
public struct ColumnKeys: Equatable, Sendable {
    public let more: [Hotkey]
    public let fewer: [Hotkey]
    /// Remapped key for the default `explain` shortcut when a non-ANSI layout places `=` or `-` on ANSI keyCode 44.
    private let explain: Hotkey?

    public init(character: (UInt16, Bool) -> String?) {
        // Layout tables can have phantom characters at media, navigation and unused key codes.
        let typingKeys = (UInt16(0)...50).filter { $0 != 36 && $0 != 48 && $0 != 49 } + [93, 94] // JIS Yen and Underscore
        func keys(for symbols: [String], fallback: Hotkey, keypad: [UInt16]) -> [Hotkey] {
            var found: [Hotkey] = []
            for shift in [false, true] {
                for code in typingKeys {
                    // The unshifted number row belongs to column jumps, including the built-in global shortcuts.
                    if !shift, KeyCodes.digits.contains(code) { continue }
                    if let text = character(code, shift), symbols.contains(text) {
                        found.append(Hotkey(keyCode: code, modifiers: shift ? .shift : []))
                    }
                }
            }
            if found.isEmpty { found.append(Hotkey(keyCode: fallback.keyCode, modifiers: [])) }
            return found + keypad.map { Hotkey(keyCode: $0, modifiers: []) }
        }
        more = keys(for: ["="], fallback: HotkeyBinding.defaultColumnsPlus, keypad: [69, 81])
        fewer = keys(for: ["-", "−"], fallback: HotkeyBinding.defaultColumnsMinus, keypad: [78])
        let explainCode = HelpDefaults.explainHotkey.keyCode
        let claimed = Set(more + fewer)
        if claimed.contains(Hotkey(keyCode: explainCode, modifiers: [])) {
            var candidate: Hotkey?
            outer: for symbol in ["/", "?"] {
                for shift in [false, true] {
                    for code in typingKeys {
                        if !shift, KeyCodes.digits.contains(code) { continue }
                        let key = Hotkey(keyCode: code, modifiers: shift ? .shift : [])
                        guard !claimed.contains(key), character(code, shift) == symbol else { continue }
                        candidate = key
                        break outer
                    }
                }
            }
            explain = candidate
        } else {
            explain = nil
        }
    }

    static let ansi = ColumnKeys { code, shift in
        guard !shift else { return nil }
        return code == 24 ? "=" : (code == 27 ? "-" : nil)
    }

    func navigation(for keyCode: UInt16, shift: Bool) -> NavKey? {
        if shift {
            let shifted = Hotkey(keyCode: keyCode, modifiers: .shift)
            if more.contains(shifted) { return .columnsPlus }
            if fewer.contains(shifted) { return .columnsMinus }
        }
        let unshifted = Hotkey(keyCode: keyCode, modifiers: [])
        if more.contains(unshifted) { return .columnsPlus }
        if fewer.contains(unshifted) { return .columnsMinus }
        return nil
    }

    /// Only the original built-in bindings follow the layout. User-recorded shortcuts keep their key codes.
    public func bindings(for binding: HotkeyBinding) -> [HotkeyBinding] {
        let keys: [Hotkey]
        switch binding.id {
        case "columns-plus" where binding.hotkey == HotkeyBinding.defaultColumnsPlus: keys = more
        case "columns-minus" where binding.hotkey == HotkeyBinding.defaultColumnsMinus: keys = fewer
        case "explain" where binding.hotkey == HelpDefaults.explainHotkey:
            guard let explain else { return [binding] }
            keys = [explain]
        default: return [binding]
        }
        return keys.map { key in
            var resolved = binding
            resolved.hotkey = Hotkey(keyCode: key.keyCode, modifiers: binding.hotkey.modifiers.union(key.modifiers))
            return resolved
        }
    }
}
