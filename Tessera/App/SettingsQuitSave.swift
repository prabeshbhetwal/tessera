import AppKit
import Carbon

/// Give the store a bounded chance to flush without waiting for a blocked filesystem operation to unwind.
@MainActor
enum SettingsQuitSave {
    enum Outcome: Equatable, Sendable {
        case saved, failed, timedOut

        var message: String {
            switch self {
            case .saved: ""
            case .failed: "Tessera couldn’t save your latest changes. Keep Tessera open to try again."
            case .timedOut: "Saving your latest changes is taking too long. Keep Tessera open to try again."
            }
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

    static func run(timeout: Duration = .seconds(2), save: @escaping @MainActor () async -> Bool) async -> Outcome {
        let (outcomes, continuation) = AsyncStream.makeStream(of: Outcome.self, bufferingPolicy: .bufferingOldest(1))
        let flush = Task {
            let saved = await save()
            continuation.yield(saved ? .saved : .failed)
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
