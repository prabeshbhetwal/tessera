import TesseraCore

/// Runs a `Command` and returns its result. Implemented by `CommandExecutor` (M2 Track I).
@MainActor
protocol CommandExecuting: AnyObject {
    func execute(_ command: Command, source: CommandSource) async -> CommandResult
}

/// Single entry point every automation surface uses (hotkeys, URL, CLI socket, AppleScript, App Intents).
@MainActor
enum CommandBridge {
    private enum WaitOutcome: Sendable {
        case ready
        case timedOut
        case cancelled
    }

    private struct Waiter {
        let continuation: CheckedContinuation<WaitOutcome, Never>
        let timeout: Task<Void, Never>
    }

    private static let startupTimeout: Duration = .seconds(3)
    private static var nextWaiterID: UInt64 = 0
    private static var waiters: [UInt64: Waiter] = [:]

    static var executor: (any CommandExecuting)? {
        didSet {
            guard executor != nil else { return }
            resumeAllWaiters()
        }
    }

    /// Live cycle names for App Intents dynamic options; defaults to built-in cycles before startup finishes.
    static var cycleNames: () -> [String] = { Cycle.defaults.map(\.name) }
    /// Live names of the saved layouts, for the same options.
    static var layoutNames: () -> [String] = { [] }
    struct CoachRequest: Sendable {
        let event: HelpEvent
        let action: CoachAction
    }
    @TaskLocal static var coachRequest: CoachRequest?

    static func execute(_ command: Command, source: CommandSource = .automation,
                        coachRequest request: CoachRequest? = nil) async -> CommandResult {
        if source == .hotkey {
            switch command {
            case .exportSettings, .importSettings:
                return .failure("Manage settings files in Settings or through an automation tool.")
            case .soloWindow, .finishDrag, .undoAndSkipAutoTile, .saveLayout:
                return .failure("This action isn’t available as a keyboard shortcut.")
            default: break
            }
        }
        let target: any CommandExecuting
        if let executor {
            guard !Task.isCancelled else {
                return .failure("Command cancelled.")
            }
            target = executor
        } else {
            switch await waitForExecutor() {
            case .ready:
                guard !Task.isCancelled else {
                    return .failure("Command cancelled while Tessera was starting up.")
                }
                guard let executor else { return .failure("Tessera is still starting up.") }
                target = executor
            case .timedOut:
                return .timeout("Tessera is still starting up.")
            case .cancelled:
                return .failure("Command cancelled while Tessera was starting up.")
            }
        }
        let finished = Diagnostics.begin(.running(command, source: source))
        let result = await $coachRequest.withValue(source == .coach ? request : nil) {
            await target.execute(command, source: source)
        }
        finished(DiagnosticOutcome(result))
        return result
    }

    /// Waits up to `startupTimeout` for the app's settings and executor to finish initialising.
    static func waitUntilReady() async {
        _ = await waitForExecutor()
    }

    private static func waitForExecutor() async -> WaitOutcome {
        if Task.isCancelled { return .cancelled }
        if executor != nil { return .ready }
        nextWaiterID &+= 1
        let id = nextWaiterID
        let outcome: WaitOutcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: .cancelled)
                    return
                }
                if executor != nil {
                    continuation.resume(returning: .ready)
                    return
                }
                let timeout = Task { @MainActor in
                    do { try await Task.sleep(for: startupTimeout) } catch { return }
                    finishWaiter(id, outcome: .timedOut)
                }
                waiters[id] = Waiter(continuation: continuation, timeout: timeout)
            }
        } onCancel: {
            Task { @MainActor in finishWaiter(id, outcome: .cancelled) }
        }
        return Task.isCancelled ? .cancelled : outcome
    }

    private static func resumeAllWaiters() {
        let pending = waiters
        waiters.removeAll()
        for id in pending.keys.sorted() {
            guard let waiter = pending[id] else { continue }
            waiter.timeout.cancel()
            waiter.continuation.resume(returning: .ready)
        }
    }

    private static func finishWaiter(_ id: UInt64, outcome: WaitOutcome) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.timeout.cancel()
        waiter.continuation.resume(returning: outcome)
    }
}
