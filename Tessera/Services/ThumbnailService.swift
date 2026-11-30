import CoreGraphics
import os
import ScreenCaptureKit

/// One ScreenCaptureKit snapshot per session, with a 150 ms budget. Nil on timeout, error or no permission.
actor ThumbnailService {
    private static let budget: Duration = .milliseconds(150)

    func snapshot(windowID: CGWindowID, isAllowed: @escaping @MainActor @Sendable () -> Bool) async -> CGImage? {
        // Preflight only: never trigger the Screen Recording prompt from the hot path.
        guard CGPreflightScreenCaptureAccess() else { return nil }
        let gate = FirstResult()
        return await withCheckedContinuation { continuation in
            gate.arm(continuation)
            let capture = Task {
                gate.finish(await Self.capture(windowID, isAllowed: isAllowed))
            }
            Task {
                try? await Task.sleep(for: Self.budget)
                gate.finish(nil)
                capture.cancel()
            }
        }
    }

    private static func capture(_ windowID: CGWindowID, isAllowed: @MainActor @Sendable () -> Bool) async -> CGImage? {
        do {
            let content = try await SCShareableContent.current
            // The window list is asynchronous. The Ring target may have been excluded or the session closed.
            guard let window = content.windows.first(where: { $0.windowID == windowID }), !Task.isCancelled,
                  await isAllowed(), !Task.isCancelled else { return nil }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            config.width = max(1, Int(filter.contentRect.width * scale))
            config.height = max(1, Int(filter.contentRect.height * scale))
            config.showsCursor = false
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            return nil
        }
    }
}

/// Resumes a continuation with whichever result arrives first; later results are dropped.
private final class FirstResult: Sendable {
    private let continuation = OSAllocatedUnfairLock<CheckedContinuation<CGImage?, Never>?>(uncheckedState: nil)

    func arm(_ c: CheckedContinuation<CGImage?, Never>) {
        continuation.withLockUnchecked { $0 = c }
    }

    func finish(_ image: CGImage?) {
        let c = continuation.withLockUnchecked { state -> CheckedContinuation<CGImage?, Never>? in
            defer { state = nil }
            return state
        }
        c?.resume(returning: image)
    }
}
