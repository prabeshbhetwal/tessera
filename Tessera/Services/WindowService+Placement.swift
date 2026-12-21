import AppKit
import ApplicationServices
import os

/// A newer command or Undo revokes a queued write before the next AX request.
final class FrameWritePermit: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    var isCurrent: Bool { cancelled.withLock { !$0 } }
    func revoke() { cancelled.withLock { $0 = true } }
}

/// Writes from independent apps can overlap. Undo uses the same lane as an in-flight write for its app,
/// so the restore cannot race the last outstanding AX request.
enum FrameWriteLane {
    private static let queues = (0..<16).map {
        DispatchQueue(label: "com.prabeshbhetwal.Tessera.ax-placement.\($0)", qos: .userInitiated)
    }

    static func queue(for pid: pid_t) -> DispatchQueue {
        queues[Int(UInt32(bitPattern: pid) % UInt32(queues.count))]
    }
}

/// Writing frames: the exact write and the glide toward it. Kept apart from `WindowService.swift` for its line limit.
extension WindowService {
    /// Writes an AX frame with Enhanced UI temporarily off. Nil if any write was accepted; otherwise the first
    /// write's error, which is logged. Stops before the next write once `valid` fails (a display or Space changed).
    /// `positionOnly` moves without resizing (re-anchoring a size-constrained window).
    func setFrame(_ goal: CGRect, on window: WindowRef, crossingDisplays: Bool, valid: () -> Bool = { true },
                  positionOnly: Bool = false) -> AXError? {
        guard valid() else { return .cannotComplete }
        if let writeOverride { return writeOverride(goal, window, crossingDisplays) ? nil : .cannotComplete }
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, Self.timeout)
        AXUIElementSetMessagingTimeout(window.element, Self.timeout)
        beginSuppressingEnhancedUI(pid: window.pid, app: app)
        defer { endSuppressingEnhancedUI(pid: window.pid, app: app) }
        return FrameWriteLane.queue(for: window.pid).sync {
            Self.writeFrame(goal, on: window, crossingDisplays: crossingDisplays, positionOnly: positionOnly, valid: valid)
        }
    }

    func writeFrameAsync(_ goal: CGRect, on window: WindowRef, crossingDisplays: Bool, positionOnly: Bool = false,
                         permit: FrameWritePermit, ticket: WindowMutationContext.Ticket, displayKeys: Set<String>) async -> AXError? {
        if let writeOverride { return writeOverride(goal, window, crossingDisplays) ? nil : .cannotComplete }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                FrameWriteLane.queue(for: window.pid).async { [mutationContext] in
                    let result = Self.writeFrame(goal, on: window, crossingDisplays: crossingDisplays, positionOnly: positionOnly) {
                        permit.isCurrent && mutationContext.isCurrent(ticket, on: displayKeys)
                    }
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            permit.revoke()
        }
    }

    private static func writeFrame(_ goal: CGRect, on window: WindowRef, crossingDisplays: Bool, positionOnly: Bool,
                                   valid: () -> Bool) -> AXError? {
        let element = window.element
        let writes: [() -> AXError] = positionOnly ? [{ AX.setPosition(element, goal.origin) }]
            : crossingDisplays
            ? [{ AX.setSize(element, goal.size) }, { AX.setPosition(element, goal.origin) }, { AX.setSize(element, goal.size) }]
            : [{ AX.setPosition(element, goal.origin) }, { AX.setSize(element, goal.size) }]
        var results: [AXError] = []
        for write in writes {
            guard valid() else { break }
            results.append(write())
        }
        if results.contains(.apiDisabled) {
            Self.log.notice("set frame failed (apiDisabled) for \(window.bundleID ?? "?", privacy: .public)")
            return .apiDisabled
        }
        guard !results.contains(.success) else { return nil }
        let error = results.first ?? .cannotComplete
        Self.log.notice("set frame failed for \(window.bundleID ?? "?", privacy: .public): AXError \(error.rawValue, privacy: .public)")
        return error
    }

    /// Eases (cubic ease-out) from `start` toward `goal` in AX coordinates, without the final exact write.
    /// False when a newer move of the same window took over, or `valid` failed. The actor is free between frames.
    func glide(
        _ window: WindowRef, from start: CGRect, to goal: CGRect, duration: Double, key: UndoKey, generation: Int,
        permit: FrameWritePermit, ticket: WindowMutationContext.Ticket, displayKeys: Set<String>, valid: () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let begin = clock.now
        let total = Duration.seconds(duration)
        while true {
            guard valid(), mutationContext.isCurrent(ticket, on: displayKeys, refreshSpaces: true) else { return false }
            let t = min((clock.now - begin) / total, 1)
            if t >= 1 { return true }
            let e = 1 - pow(1 - t, 3)
            let frame = CGRect(
                x: start.minX + (goal.minX - start.minX) * e, y: start.minY + (goal.minY - start.minY) * e,
                width: start.width + (goal.width - start.width) * e, height: start.height + (goal.height - start.height) * e)
            _ = await writeFrameAsync(frame, on: window, crossingDisplays: false, permit: permit,
                                      ticket: ticket, displayKeys: displayKeys)
            guard generations[key] == generation, valid() else { return false }
            let slept = (try? await Task.sleep(for: Self.frameInterval)) != nil  // cancelled: stop, don't spin
            guard generations[key] == generation, slept else { return false }
        }
    }

    func beginSuppressingEnhancedUI(pid: pid_t, app: AXUIElement) {
        if var active = enhancedUISuppressions[pid] {
            active.count += 1
            enhancedUISuppressions[pid] = active
            return
        }
        let wasEnabled = FrameWriteLane.queue(for: pid).sync {
            let enabled = AX.bool(app, Self.enhancedUI) == true
            if enabled { AX.setBool(app, Self.enhancedUI, false) }
            return enabled
        }
        enhancedUISuppressions[pid] = (count: 1, wasEnabled: wasEnabled)
    }

    func endSuppressingEnhancedUI(pid: pid_t, app: AXUIElement) {
        guard var active = enhancedUISuppressions[pid] else { return }
        active.count -= 1
        if active.count > 0 {
            enhancedUISuppressions[pid] = active
            return
        }
        enhancedUISuppressions[pid] = nil
        if active.wasEnabled { FrameWriteLane.queue(for: pid).sync { AX.setBool(app, Self.enhancedUI, true) } }
    }
}
