import Foundation
import TesseraIPC

/// What a diagnostic report may say. Every name here is fixed, so a report can't pick up a window title, another app's
/// name or anything the person typed.
public enum DiagnosticOperation: Equatable, Sendable {
    case launch
    case command(String, source: CommandSource)
    case ringSnap

    /// The operation for a command: which kind it is, never what it applies to.
    public static func running(_ command: Command, source: CommandSource) -> DiagnosticOperation {
        .command(command.diagnosticName, source: source)
    }

    public var name: String {
        switch self {
        case .launch: "launch"
        case .command(let name, _): "command.\(name)"
        case .ringSnap: "ring.snap"
        }
    }
}

public enum DiagnosticOutcome: String, Sendable {
    case done, refused, superseded
    case timedOut = "timed_out"

    public init(_ result: CommandResult) {
        if result.superseded == true {
            self = .superseded
        } else if result.ok {
            self = .done
        } else {
            self = result.errorCode == CommandResult.timeoutErrorCode ? .timedOut : .refused
        }
    }
}

public enum DiagnosticProblem: String, CaseIterable, Sendable {
    case settingsSaveFailed = "settings_save_failed"
    case triggerBlocked = "trigger_blocked"
    case settingsRepaired = "settings_repaired"
    case updateStopped = "update_stopped"
    case commandLineLinkFailed = "command_line_link_failed"

    /// Worth someone's attention. The rest is often the network or the person's own setup, so it is only logged.
    public var needsAttention: Bool { self == .settingsSaveFailed || self == .triggerBlocked }
    public var losesData: Bool { self == .settingsSaveFailed }
}

/// Sends reports. The app installs one; the command-line tool and the native checks run without.
@MainActor
public protocol DiagnosticsBackend: AnyObject {
    func start()
    /// Stops reporting. `forgetting` also removes whatever is still stored on this Mac.
    func stop(forgetting: Bool)
    func begin(_ operation: DiagnosticOperation) -> (@MainActor (DiagnosticOutcome) -> Void)?
    func report(_ problem: DiagnosticProblem, errorDomain: String?, errorCode: Int?)
    func send(feedback: String, replyTo: String?)
}

/// Crash, hang and performance reports. Nothing starts, and nothing is recorded, until the person turns them on.
@MainActor
public enum Diagnostics {
    /// Kept in this Mac's preferences, outside exported settings: importing someone's settings never turns reports on.
    nonisolated public static let consentKey = "sendsDiagnosticReports"

    public static var backend: (any DiagnosticsBackend)?
    public private(set) static var isRunning = false

    public static func setAllowed(_ allowed: Bool) {
        guard let backend, allowed != isRunning else { return }
        isRunning = allowed
        if allowed { backend.start() } else { backend.stop(forgetting: true) }
    }

    /// Ends the session as the app quits. The next launch sends anything still waiting.
    public static func finish() {
        guard isRunning else { return }
        isRunning = false
        backend?.stop(forgetting: false)
    }

    /// Times an operation until the returned closure is called with how it went.
    public static func begin(_ operation: DiagnosticOperation) -> @MainActor (DiagnosticOutcome) -> Void {
        guard isRunning, let finish = backend?.begin(operation) else { return { _ in } }
        return finish
    }

    /// Passes on an error's domain and code. Its description can hold a path, so that stays here.
    public static func report(_ problem: DiagnosticProblem, _ error: (any Error)? = nil) {
        guard isRunning else { return }
        let error = error.map { $0 as NSError }
        backend?.report(problem, errorDomain: error.map { DiagnosticText.identifier($0.domain) }, errorCode: error?.code)
    }

    /// False when reports are off or there is nothing to send.
    public static func send(feedback: String, replyTo: String?) -> Bool {
        let message = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isRunning, let backend, !message.isEmpty else { return false }
        let address = replyTo?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        backend.send(feedback: message, replyTo: address.isEmpty ? nil : address)
        return true
    }
}

extension Command {
    /// A fixed name for the kind of command. It leaves out layout and cycle names, displays, apps and paths.
    public var diagnosticName: String {
        switch self {
        case .apply: "apply"
        case .cycle: "cycle"
        case .columns: "columns"
        case .moveToDisplay: "move_to_display"
        case .tileWindows: "tile_windows"
        case .tileEvenly: "tile_evenly"
        case .rememberSplit: "remember_split"
        case .forgetSplit: "forget_split"
        case .applyLayout: "apply_layout"
        case .saveLayout: "save_layout"
        case .restoreDesk: "restore_desk"
        case .explain: "explain"
        case .undo: "undo"
        case .redo: "redo"
        case .soloWindow: "solo_window"
        case .finishDrag: "finish_drag"
        case .undoAndSkipAutoTile: "undo_and_skip_auto_tile"
        case .openSettings: "open_settings"
        case .listDisplays: "list_displays"
        case .describeWindow: "describe_window"
        case .exportSettings: "export_settings"
        case .importSettings: "import_settings"
        }
    }
}
