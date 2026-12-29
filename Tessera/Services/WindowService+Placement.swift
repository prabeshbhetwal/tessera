import AppKit
import ApplicationServices
import os
import TesseraCore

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

    /// Runs `work` after everything already queued for `pid`, without blocking the caller's actor.
    static func run<T: Sendable>(for pid: pid_t, _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue(for: pid).async { continuation.resume(returning: work()) }
        }
    }
}

/// An app's `AXEnhancedUserInterface`, which makes it animate every frame write. Read and set on its `FrameWriteLane`.
struct EnhancedUI: Sendable {
    let isOn: @Sendable (pid_t) -> Bool
    let set: @Sendable (pid_t, Bool) -> Void

    static let live = EnhancedUI(isOn: { AX.bool(app($0), attribute) == true }, set: { AX.setBool(app($0), attribute, $1) })
    static let off = EnhancedUI(isOn: { _ in false }, set: { _, _ in })

    private static let attribute = "AXEnhancedUserInterface"
    private static func app(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, WindowService.timeout)
        return app
    }
}

/// Where a window being moved was last seen at rest: what Undo puts it back to. Shared by the moves and restores that
/// take the window over from each other, and empty until one of them has read it. Only frames that were read go in,
/// never one a restore was still aiming for.
final class RestingFrame: Sendable {
    typealias Value = (frame: CGRect, placement: WindowPlacementSnapshot)
    private let state = OSAllocatedUnfairLock<Value?>(initialState: nil)
    var value: Value? { state.withLock { $0 } }

    /// Keeps the first frame read: whatever a later look finds may be mid-glide.
    @discardableResult func found(_ frame: CGRect, in topology: WindowTopology) -> Value {
        state.withLock { state in
            let value = state ?? (frame, topology.placement(frame))
            state = value
            return value
        }
    }

    /// A verified restore: the window rests here now.
    func landed(_ frame: CGRect, in topology: WindowTopology) { state.withLock { $0 = (frame, topology.placement(frame)) } }
}

/// One move's hold on its window, and what Undo needs to reverse it.
struct MoveClaim {
    let generation: Int
    let permit: FrameWritePermit
    let resting: RestingFrame
    let order: Int
}

/// Writing frames: the exact write and the glide toward it. Kept apart from `WindowService.swift` for its line limit.
extension WindowService {
    func writeFrameAsync(_ goal: CGRect, on window: WindowRef, crossingDisplays: Bool, positionOnly: Bool = false,
                         permit: FrameWritePermit, ticket: WindowMutationContext.Ticket, displayKeys: Set<String>,
                         first: FirstWrite? = nil) async -> AXError? {
        return await withTaskCancellationHandler {
            await FrameWriteLane.run(for: window.pid) { [mutationContext, writeOverride] in
                guard first?.mayBegin() != false else { return .cannotComplete }
                let valid = { permit.isCurrent && mutationContext.isCurrent(ticket, on: displayKeys) }
                if let writeOverride { return valid() && writeOverride(goal, window, crossingDisplays) ? nil : .cannotComplete }
                return Self.writeFrame(goal, on: window, crossingDisplays: crossingDisplays, positionOnly: positionOnly, valid: valid)
            }
        } onCancel: {
            permit.revoke()
        }
    }

    /// Nil if any write was accepted; otherwise the first write's error, which is logged. Stops before the next write
    /// once `valid` fails (a newer move, or a display or Space changed). `positionOnly` moves without resizing
    /// (re-anchoring a size-constrained window). Runs on the app's `FrameWriteLane`.
    static func writeFrame(_ goal: CGRect, on window: WindowRef, crossingDisplays: Bool, positionOnly: Bool = false,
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
    /// False when a newer move of the same window took over, `first` was held back, or `valid` failed. The actor is free between frames.
    func glide(
        _ window: WindowRef, from start: CGRect, to goal: CGRect, duration: Double, key: UndoKey, generation: Int,
        permit: FrameWritePermit, ticket: WindowMutationContext.Ticket, displayKeys: Set<String>, first: FirstWrite?, valid: () -> Bool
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
                                      ticket: ticket, displayKeys: displayKeys, first: first)
            guard generations[key] == generation, first?.wasHeld != true, valid() else { return false }
            let slept = (try? await Task.sleep(for: Self.frameInterval)) != nil  // cancelled: stop, don't spin
            guard generations[key] == generation, slept else { return false }
        }
    }

    /// Claims the window for a move to `goal`, from the frame Undo puts it back to. Nothing undone before it can be redone.
    func beginMove(of window: WindowRef, from resting: RestingFrame, to goal: CGRect, batch: Int?) -> MoveClaim {
        let key = Self.key(for: window)
        redo.clear()
        invalidateGroupCommits(for: key)
        let (generation, permit) = claim(key, from: resting)
        // A Tile's moves all take the order of the Tile, so a move started after it undoes first.
        let order = batch.flatMap { batchOrders[$0] } ?? generation
        inFlight[key] = (window, resting, goal, batch, generation, order)
        return MoveClaim(generation: generation, permit: permit, resting: resting, order: order)
    }

    func endMove(_ key: UndoKey, _ claim: MoveClaim) {
        release(key, generation: claim.generation)
        if inFlight[key]?.generation == claim.generation { inFlight[key] = nil }
    }

    /// Both ends run on the app's lane, in order with its writes, and neither waits for it.
    func beginSuppressingEnhancedUI(pid: pid_t) {
        if var active = enhancedUISuppressions[pid] {
            active.count += 1
            enhancedUISuppressions[pid] = active
            return
        }
        let wasEnabled = OSAllocatedUnfairLock(initialState: false)
        enhancedUISuppressions[pid] = (count: 1, wasEnabled: wasEnabled)
        FrameWriteLane.queue(for: pid).async { [enhancedUI] in
            guard enhancedUI.isOn(pid) else { return }
            enhancedUI.set(pid, false)
            wasEnabled.withLock { $0 = true }
        }
    }

    func endSuppressingEnhancedUI(pid: pid_t) {
        guard var active = enhancedUISuppressions[pid] else { return }
        active.count -= 1
        if active.count > 0 {
            enhancedUISuppressions[pid] = active
            return
        }
        enhancedUISuppressions[pid] = nil
        FrameWriteLane.queue(for: pid).async { [enhancedUI, wasEnabled = active.wasEnabled] in
            if wasEnabled.withLock({ $0 }) { enhancedUI.set(pid, true) }
        }
    }
}
