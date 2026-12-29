public enum RedoDefaults {
    /// ⌃⌥⇧Z
    public static let hotkey = Hotkey(keyCode: 6, modifiers: [.control, .option, .shift])

    /// Adds the default Redo binding when no binding has the id or the keys. Callers apply it only to files older than
    /// Redo, so a binding the person deleted later is never added again.
    public static func offeringHotkey(_ s: TesseraSettings) -> TesseraSettings {
        guard !s.hotkeys.contains(where: { $0.id == "redo" || $0.hotkey == hotkey }) else { return s }
        var out = s
        out.hotkeys.append(HotkeyBinding(id: "redo", hotkey: hotkey, command: .redo))
        return out
    }
}
