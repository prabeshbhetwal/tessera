import os
import AppKit
import Foundation

/// `#RRGGBB` / `#RRGGBBAA` <-> sRGB `CGColor`. Malformed input falls back to white.
enum HexColor {
    private static let colours = OSAllocatedUnfairLock(uncheckedState: {
        let cache = NSCache<NSString, CGColor>()
        cache.countLimit = 128
        return cache
    }())

    static func cgColor(_ hex: String, alpha: Double = 1) -> CGColor {
        let key = hex as NSString
        let colour: CGColor
        if let cached = colours.withLockUnchecked({ $0.object(forKey: key) }) {
            colour = cached
        } else {
            colour = parse(hex)
            colours.withLockUnchecked { $0.setObject(colour, forKey: key) }
        }
        return alpha == 1 ? colour : colour.copy(alpha: colour.alpha * alpha) ?? colour
    }

    private static func parse(_ hex: String) -> CGColor {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        let isHex = s.unicodeScalars.allSatisfy {
            ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") || ($0 >= "A" && $0 <= "F")
        }
        guard (s.count == 6 || s.count == 8), isHex, let v = UInt64(s, radix: 16) else {
            return CGColor(gray: 1, alpha: 1)
        }
        let rgba = s.count == 8 ? v : (v << 8) | 0xFF
        func channel(_ shift: UInt64) -> CGFloat { CGFloat((rgba >> shift) & 0xFF) / 255 }
        return CGColor(
            srgbRed: channel(24), green: channel(16), blue: channel(8),
            alpha: channel(0)
        )
    }

    /// Perceived brightness above mid-grey. Malformed input counts as light (it falls back to white).
    static func isLight(_ hex: String) -> Bool {
        guard let c = cgColor(hex).components, c.count >= 3 else { return true }
        return 0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2] > 0.5
    }

    /// Choose the ink with the larger WCAG contrast ratio against an opaque accent.
    static func contrastingInk(_ hex: String) -> CGColor {
        guard let c = cgColor(hex).components, c.count >= 3 else {
            return CGColor(gray: 0, alpha: 1)
        }
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(c[0]) + 0.7152 * linear(c[1]) + 0.0722 * linear(c[2])
        return CGColor(gray: luminance > 0.179 ? 0 : 1, alpha: 1)
    }

    static func hex(_ color: CGColor) -> String {
        guard
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let c = color.converted(to: space, intent: .defaultIntent, options: nil),
            let comps = c.components, comps.count >= 3
        else { return "#FFFFFF" }
        func byte(_ x: CGFloat) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(comps[0]), byte(comps[1]), byte(comps[2]))
    }
}

/// Read accessibility preferences on change, not on pointer or animation callbacks.
@MainActor
final class OverlayAccessibility {
    static let shared = OverlayAccessibility()
    private(set) var reduceMotion = false
    private(set) var reduceTransparency = false
    private(set) var increaseContrast = false
    private var observer: NSObjectProtocol?

    private init() {
        refresh()
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    private func refresh() {
        let workspace = NSWorkspace.shared
        reduceMotion = workspace.accessibilityDisplayShouldReduceMotion
        reduceTransparency = workspace.accessibilityDisplayShouldReduceTransparency
        increaseContrast = workspace.accessibilityDisplayShouldIncreaseContrast
    }
}
