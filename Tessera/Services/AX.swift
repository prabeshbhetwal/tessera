import ApplicationServices
import Foundation

/// Weak refcon wrapper for C `AXObserverCallback`s. Keep the box strongly retained until after the observer's
/// notifications and run-loop source are invalidated on the main thread so callbacks can never UAF.
final class AXWeakBox<Owner: AnyObject>: @unchecked Sendable {
    weak var owner: Owner?
    init(_ owner: Owner) { self.owner = owner }
}

/// Snapshot of an active `AXObserver` registration so `deinit` can invalidate run-loop sources and retain the
/// weak refcon box until teardown finishes on the main thread.
struct AXObserverRegistration: @unchecked Sendable {
    let observer: AXObserver
    let elements: [AXUIElement]
    let notifications: [String]
    let refconBox: AnyObject
}

enum AXObserverCleanup {
    static func invalidate(_ registration: AXObserverRegistration) {
        for element in registration.elements {
            for name in registration.notifications {
                AXObserverRemoveNotification(registration.observer, element, name as CFString)
            }
        }
        let source = AXObserverGetRunLoopSource(registration.observer)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        CFRunLoopSourceInvalidate(source)
        withExtendedLifetime(registration.refconBox) {}
    }

    static func invalidateFromDeinit(_ registrations: [AXObserverRegistration]) {
        guard !registrations.isEmpty else { return }
        if Thread.isMainThread {
            for registration in registrations { invalidate(registration) }
        } else {
            DispatchQueue.main.async {
                for registration in registrations { invalidate(registration) }
            }
        }
    }
}

/// Thin typed wrappers over the AX C API. No force casts: CF types are checked by type ID.
/// Moved out of `WindowService.swift` to keep that file under 300 lines. Setters return the `AXError` so a failure
/// can say why (`WindowService.failureReason`).
enum AX {
    /// Common window attributes fetched in a single batched `AXUIElementCopyMultipleAttributeValues` IPC.
    struct WindowSnapshot: @unchecked Sendable {
        let minimized: Bool
        let fullScreen: Bool
        let subrole: String?
        let frame: CGRect?
        let zoomButton: AXUIElement?
        /// The app was too busy to say what the window is; a window that has no subrole answers that instead.
        var subroleUnanswered = false
    }

    static let windowSnapshotAttributes = [
        kAXMinimizedAttribute,
        "AXFullScreen",
        kAXSubroleAttribute,
        kAXPositionAttribute,
        kAXSizeAttribute,
        kAXZoomButtonAttribute,
    ]

    /// False once the element's window or app is gone.
    static func isValid(_ element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value) != .invalidUIElement
    }

    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    /// Reads multiple attributes in one IPC via `AXUIElementCopyMultipleAttributeValues`, omitting missing attributes
    /// and `kAXValueAXErrorType` / `CFNull` placeholders so error wrappers are never mistaken for valid values.
    static func values(_ element: AXUIElement, _ attributes: [String]) -> [String: Any] {
        answers(element, attributes).values
    }

    /// `unanswered` holds the attributes whose app timed out part-way through its reply.
    typealias Answers = (values: [String: Any], unanswered: Set<String>)

    private static func answers(_ element: AXUIElement, _ attributes: [String]) -> Answers {
        guard !attributes.isEmpty else { return ([:], []) }
        var rawValues: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(
            element,
            attributes as CFArray,
            AXCopyMultipleAttributeOptions(rawValue: 0),
            &rawValues
        )
        if error == .notImplemented {
            var fallback: [String: Any] = [:]
            fallback.reserveCapacity(attributes.count)
            for attribute in attributes {
                if let v = value(element, attribute), !isPlaceholder(v) {
                    fallback[attribute] = v
                }
            }
            return (fallback, [])
        }
        guard error == .success, let array = rawValues else { return ([:], []) }
        return parse(array, attributes)
    }

    static func parse(_ array: CFArray, _ attributes: [String]) -> Answers {
        let count = min(attributes.count, CFArrayGetCount(array))
        var result: Answers = ([:], [])
        result.values.reserveCapacity(count)
        for index in 0..<count {
            guard let ptr = CFArrayGetValueAtIndex(array, index) else { continue }
            let raw: CFTypeRef = Unmanaged<AnyObject>.fromOpaque(ptr).takeUnretainedValue()
            if isPlaceholder(raw) {
                if axValue(from: raw, type: .axError, initial: AXError.success) == .cannotComplete {
                    result.unanswered.insert(attributes[index])
                }
            } else {
                result.values[attributes[index]] = raw
            }
        }
        return result
    }

    static func windowSnapshot(_ element: AXUIElement) -> WindowSnapshot? {
        windowSnapshot(from: answers(element, windowSnapshotAttributes))
    }

    static func windowSnapshot(from answers: Answers) -> WindowSnapshot? {
        let attrs = answers.values
        guard !attrs.isEmpty else { return nil }
        let frame: CGRect? = if let origin = axValue(from: attrs[kAXPositionAttribute], type: .cgPoint, initial: CGPoint.zero),
                                let size = axValue(from: attrs[kAXSizeAttribute], type: .cgSize, initial: CGSize.zero) {
            {
                let rect = CGRect(origin: origin, size: size)
                return isUsableFrame(rect) ? rect : nil
            }()
        } else {
            nil
        }
        return WindowSnapshot(
            minimized: bool(from: attrs[kAXMinimizedAttribute]) == true,
            fullScreen: bool(from: attrs["AXFullScreen"]) == true,
            subrole: attrs[kAXSubroleAttribute] as? String,
            frame: frame,
            zoomButton: Self.element(from: attrs[kAXZoomButtonAttribute]),
            subroleUnanswered: answers.unanswered.contains(kAXSubroleAttribute)
        )
    }

    /// True unless the window exposes a zoom button whose `AXEnabled` attribute explicitly answers `false`.
    static func canZoom(button: AXUIElement?, timeout: Float) -> Bool {
        guard let button else { return true }
        AXUIElementSetMessagingTimeout(button, timeout)
        return bool(button, kAXEnabledAttribute) != false
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        Self.element(from: value(element, attribute))
    }

    /// Reads position and size in a single batched AX IPC.
    static func frame(_ element: AXUIElement) -> CGRect? {
        let attrs = values(element, [kAXPositionAttribute, kAXSizeAttribute])
        guard let origin = axValue(from: attrs[kAXPositionAttribute], type: .cgPoint, initial: CGPoint.zero),
              let size = axValue(from: attrs[kAXSizeAttribute], type: .cgSize, initial: CGSize.zero) else { return nil }
        let frame = CGRect(origin: origin, size: size)
        return isUsableFrame(frame) ? frame : nil
    }

    static func isUsableFrame(_ frame: CGRect) -> Bool {
        frame.origin.x.isFinite && frame.origin.y.isFinite
            && frame.size.width > 0 && frame.size.height > 0
            && frame.maxX.isFinite && frame.maxY.isFinite
    }

    static func setPosition(_ element: AXUIElement, _ point: CGPoint) -> AXError {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return .failure }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
    }

    static func setSize(_ element: AXUIElement, _ size: CGSize) -> AXError {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return .failure }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
    }

    /// Whether the window's size can be set. AppKit answers from the window's resizability, so a fixed-size alert says
    /// no. Nil when the app didn't answer: a size Tessera can't be sure of setting is one it doesn't tile.
    static func sizeSettable(_ element: AXUIElement) -> Bool? {
        var settable: DarwinBoolean = false
        switch AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &settable) {
        case .success: return settable.boolValue
        case .cannotComplete: return nil
        default: return false
        }
    }

    static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        bool(from: value(element, attribute))
    }

    static func setBool(_ element: AXUIElement, _ attribute: String, _ on: Bool) {
        _ = AXUIElementSetAttributeValue(element, attribute as CFString, NSNumber(value: on))
    }

    private static func isPlaceholder(_ value: CFTypeRef) -> Bool {
        let typeID = CFGetTypeID(value)
        if typeID == CFNullGetTypeID() { return true }
        if typeID == AXValueGetTypeID() {
            return AXValueGetType(unsafeDowncast(value, to: AXValue.self)) == .axError
        }
        return false
    }

    private static func element(from raw: Any?) -> AXUIElement? {
        guard let raw else { return nil }
        let obj = raw as AnyObject
        guard CFGetTypeID(obj) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(obj, to: AXUIElement.self)
    }

    private static func bool(from raw: Any?) -> Bool? {
        guard let raw else { return nil }
        let obj = raw as AnyObject
        guard CFGetTypeID(obj) == CFBooleanGetTypeID() else { return nil }
        return CFBooleanGetValue(unsafeDowncast(obj, to: CFBoolean.self))
    }

    private static func axValue<T: BitwiseCopyable>(from raw: Any?, type: AXValueType, initial: T) -> T? {
        guard let raw else { return nil }
        let obj = raw as AnyObject
        guard CFGetTypeID(obj) == AXValueGetTypeID() else { return nil }
        let axVal = unsafeDowncast(obj, to: AXValue.self)
        guard AXValueGetType(axVal) == type else { return nil }
        var out = initial
        return AXValueGetValue(axVal, type, &out) ? out : nil
    }
}
