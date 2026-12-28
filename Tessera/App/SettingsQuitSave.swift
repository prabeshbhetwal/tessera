import AppKit
import Carbon

/// Give the store a bounded chance to flush without waiting for a blocked filesystem operation to unwind.
@MainActor
enum SettingsQuitSave {
    enum Outcome: Equatable, Sendable {
        case saved, failed, importFailed, timedOut

        var message: String {
            switch self {
            case .saved: ""
            case .failed: "Tessera couldn’t finish writing your settings."
            case .importFailed: "Tessera couldn’t complete the settings import."
            case .timedOut: "Saving your latest changes is taking too long."
            }
        }

        func resolving(pending: Bool, importFailed: Bool) -> Self {
            if pending { return self == .failed ? .failed : .timedOut }
            return importFailed || self == .importFailed ? .importFailed : .saved
        }
    }

    static func canAskToQuit(event: NSAppleEventDescriptor?, relaunchingForUpdate: Bool) -> Bool {
        guard !relaunchingForUpdate else { return false }
        let reason = event?.attributeDescriptor(forKeyword: kAEQuitReason)
            ?? event?.paramDescriptor(forKeyword: kAEQuitReason)
        switch reason?.enumCodeValue {
        case kAEReallyLogOut, kAELogOut, kAERestart, kAEShutDown, kAEQuitAll: return false
        default: return true
        }
    }

    static func run(timeout: Duration = .seconds(2), save: @escaping @MainActor () async -> Outcome) async -> Outcome {
        let (outcomes, continuation) = AsyncStream.makeStream(of: Outcome.self, bufferingPolicy: .bufferingOldest(1))
        let flush = Task {
            continuation.yield(await save())
        }
        let deadline = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            continuation.yield(.timedOut)
        }
        defer {
            flush.cancel()
            deadline.cancel()
            continuation.finish()
        }
        var pending = outcomes.makeAsyncIterator()
        return await pending.next(isolation: MainActor.shared) ?? .timedOut
    }
}
