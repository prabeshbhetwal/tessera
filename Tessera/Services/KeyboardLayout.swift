import Carbon
import Foundation
import Observation
import os
import TesseraCore

extension Notification.Name {
    static let tesseraKeyboardLayoutChanged = Notification.Name("TesseraKeyboardLayoutChanged")
}

/// Bumped when the person switches input source, so views showing key names draw them again.
@MainActor
@Observable
final class KeyboardLayout {
    static let shared = KeyboardLayout()
    var revision = 0
}

/// Human names for virtual key codes, following the current keyboard layout for character keys.
enum KeyNames {
    static let special: [UInt16: String] = [
        123: "←", 124: "→", 125: "↓", 126: "↑", 36: "↩", 76: "⌤", 48: "⇥", 49: "Space", 51: "⌫", 117: "⌦",
        53: "⎋", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟", 114: "Help",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9",
        109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17",
        79: "F18", 80: "F19", 90: "F20",
    ]

    /// Keys for which macOS sets the fn flag on its own, so fn is not part of the shortcut.
    static let implicitFunction: Set<UInt16> = [123, 124, 125, 126, 115, 119, 116, 121, 117, 114]
    /// F1 … F20, in order.
    static let functionKeyOrder: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
    static let functionKeys = Set(functionKeyOrder)

    static func name(for keyCode: UInt16) -> String {
        if let special = special[keyCode] { return special }
        _ = layoutObserver
        // A view drawing this name observes the layout, so its label follows an input source change.
        if Thread.isMainThread { MainActor.assumeIsolated { _ = KeyboardLayout.shared.revision } }
        let (layout, cached) = layoutNames.withLock { ($0.revision, $0.names[keyCode]) }
        if let cached { return cached }
        let name = character(for: keyCode, shift: false, data: layoutData(), keyboardType: UInt32(LMGetKbdType())) ?? "Key \(keyCode)"
        // A switch while this was read leaves the name to the new layout's next read.
        layoutNames.withLock { if $0.revision == layout { $0.names[keyCode] = name } }
        return name
    }

    /// Character keys' names in the current layout; emptied when the person switches input source.
    private struct Names: Sendable {
        var revision = 0
        var names: [UInt16: String] = [:]
        var columnKeys: ColumnKeys?
    }
    private static let layoutNames = OSAllocatedUnfairLock(initialState: Names())

    static var columnKeys: ColumnKeys {
        _ = layoutObserver
        if Thread.isMainThread { MainActor.assumeIsolated { _ = KeyboardLayout.shared.revision } }
        let (revision, cached) = layoutNames.withLock { ($0.revision, $0.columnKeys) }
        if let cached { return cached }
        let keys = columnKeys(in: layoutData())
        layoutNames.withLock { if $0.revision == revision { $0.columnKeys = keys } }
        return keys
    }

    static func columnKeys(in data: Data?) -> ColumnKeys {
        let keyboardType = UInt32(LMGetKbdType())
        return ColumnKeys { code, shift in character(for: code, shift: shift, data: data, keyboardType: keyboardType) }
    }

    // Created once on first use and never mutated; the token is only kept to keep the observation alive.
    nonisolated(unsafe) private static let layoutObserver: NSObjectProtocol = DistributedNotificationCenter.default().addObserver(
        forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
    ) { _ in
        layoutNames.withLock { $0 = Names(revision: $0.revision &+ 1) }
        MainActor.assumeIsolated {
            KeyboardLayout.shared.revision &+= 1
            NotificationCenter.default.post(name: .tesseraKeyboardLayoutChanged, object: nil)
        }
    }

    private static func layoutData() -> Data? {
        for source in [TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
                       TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()] {
            if let source, let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) {
                return Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
            }
        }
        return nil
    }

    private static func character(for keyCode: UInt16, shift: Bool, data: Data?, keyboardType: UInt32) -> String? {
        guard let data else { return nil }
        let modifiers = shift ? UInt32(shiftKey >> 8) : 0
        var deadKeys: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { buffer -> OSStatus in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(
                layout, keyCode, UInt16(kUCKeyActionDisplay), modifiers, keyboardType,
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, chars.count, &length, &chars
            )
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: chars, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text.uppercased()
    }
}
