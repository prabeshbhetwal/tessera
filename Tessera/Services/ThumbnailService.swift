import CoreGraphics
import os
import ScreenCaptureKit

/// One ScreenCaptureKit snapshot per session, with a 150 ms budget. Nil on timeout, error or no permission.
actor ThumbnailService {
    private static let budget: Duration = .milliseconds(150)
    /// Caps captured pixel dimensions so 5K/ultrawide windows fit reliably within the 150 ms budget.
    private static let maxPixelDimension: CGFloat = 1920
    /// Caps concurrent ScreenCaptureKit captures so timed-out captures never pile up on rapid Ring opens.
    private static let maxInFlight = 2
    private static let inFlight = OSAllocatedUnfairLock(initialState: 0)

    func snapshot(windowID: CGWindowID, isAllowed: @escaping @MainActor @Sendable () -> Bool) async -> CGImage? {
        // Preflight only: never trigger the Screen Recording prompt from the hot path.
        guard CGPreflightScreenCaptureAccess(), !Task.isCancelled else { return nil }
        let gate = FirstResult()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                gate.arm(continuation)
                let capture = Task {
                    gate.finish(await Self.capture(windowID, isAllowed: isAllowed))
                }
                let timeout = Task {
                    try? await Task.sleep(for: Self.budget)
                    gate.finish(nil)
                }
                gate.attach(capture: capture, timeout: timeout)
            }
        } onCancel: {
            gate.finish(nil)
        }
    }

    private static func capture(_ windowID: CGWindowID, isAllowed: @MainActor @Sendable () -> Bool) async -> CGImage? {
        let acquired = inFlight.withLock { count -> Bool in
            guard count < maxInFlight else { return false }
            count += 1
            return true
        }
        guard acquired else { return nil }
        defer { inFlight.withLock { $0 -= 1 } }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            // The window list is asynchronous. The Ring target may have been excluded or the session closed.
            guard let window = content.windows.first(where: { $0.windowID == windowID }), !Task.isCancelled,
                  await isAllowed(), !Task.isCancelled, CGPreflightScreenCaptureAccess() else { return nil }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            let rawWidth = max(1, filter.contentRect.width * scale)
            let rawHeight = max(1, filter.contentRect.height * scale)
            let longest = max(rawWidth, rawHeight)
            let factor = longest > maxPixelDimension ? maxPixelDimension / longest : 1
            config.width = max(1, Int((rawWidth * factor).rounded()))
            config.height = max(1, Int((rawHeight * factor).rounded()))
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return !Task.isCancelled && CGPreflightScreenCaptureAccess() ? image : nil
        } catch {
            return nil
        }
    }
}

/// Resumes a continuation with whichever result arrives first (or cancellation); later results are dropped.
private final class FirstResult: Sendable {
    private struct State {
        var continuation: CheckedContinuation<CGImage?, Never>?
        var completed = false
        var tasks: [Task<Void, Never>] = []
    }

    private let state = OSAllocatedUnfairLock<State>(uncheckedState: State())

    func arm(_ c: CheckedContinuation<CGImage?, Never>) {
        let alreadyCompleted = state.withLockUnchecked { s -> Bool in
            if s.completed { return true }
            s.continuation = c
            return false
        }
        if alreadyCompleted { c.resume(returning: nil) }
    }

    func attach(capture: Task<Void, Never>, timeout: Task<Void, Never>) {
        let cancelNow = state.withLockUnchecked { s -> Bool in
            if s.completed { return true }
            s.tasks = [capture, timeout]
            return false
        }
        if cancelNow {
            capture.cancel()
            timeout.cancel()
        }
    }

    func finish(_ image: CGImage?) {
        let (continuation, tasks) = state.withLockUnchecked { s -> (CheckedContinuation<CGImage?, Never>?, [Task<Void, Never>]) in
            guard !s.completed else { return (nil, []) }
            s.completed = true
            let c = s.continuation
            let t = s.tasks
            s.continuation = nil
            s.tasks = []
            return (c, t)
        }
        for task in tasks { task.cancel() }
        continuation?.resume(returning: image)
    }
}
