import TesseraCore

/// Runs a `Command` and returns its result. Implemented by `CommandExecutor` (M2 Track I).
@MainActor
protocol CommandExecuting: AnyObject {
    func execute(_ command: Command, source: CommandSource) async -> CommandResult
}

/// Single entry point every automation surface uses (hotkeys, URL, CLI socket, AppleScript, App Intents).
@MainActor
enum CommandBridge {
    static var executor: (any CommandExecuting)?
    /// Live cycle names for App Intents dynamic options; defaults to built-in cycles before startup finishes.
    static var cycleNames: () -> [String] = { Cycle.defaults.map(\.name) }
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
            default: break
            }
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while executor == nil, ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(20)) }
            catch { return .failure("Command cancelled while Tessera was starting up.") }
        }
        guard let executor else { return .failure("Tessera is still starting up.") }
        return await $coachRequest.withValue(source == .coach ? request : nil) {
            await executor.execute(command, source: source)
        }
    }
}
