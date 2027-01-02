import Foundation
import Testing
@testable import TesseraCore

@Suite struct DiagnosticTextTests {
    @Test func keepsOnlyAFileName() {
        #expect(DiagnosticText.fileName("/Users/sam/Applications/Tessera.app/Contents/MacOS/Tessera") == "Tessera")
        #expect(DiagnosticText.fileName("libobjc.A.dylib") == "libobjc.A.dylib")
        #expect(DiagnosticText.fileName("") == "")
    }

    @Test func refusesAnIdentifierThatCouldHoldWords() {
        #expect(DiagnosticText.identifier("NSCocoaErrorDomain") == "NSCocoaErrorDomain")
        #expect(DiagnosticText.identifier("TesseraCore.SettingsError") == "TesseraCore.SettingsError")
        #expect(DiagnosticText.identifier("Sam's layout") == "other")
        #expect(DiagnosticText.identifier("/Users/sam") == "other")
    }
}

@Suite struct DiagnosticNameTests {
    /// Words only the person could have supplied must not reach a command's name.
    @Test func commandNamesLeaveOutWhatThePersonWrote() {
        let commands: [Command] = [
            .cycle(name: "Private"), .applyLayout(name: "Private"), .saveLayout(name: "Private", replacing: true),
            .exportSettings(path: "/Users/Private/a.json"), .importSettings(path: "/Users/Private/a.json"),
            .undoAndSkipAutoTile(bundleID: "com.Private.app", appName: "Private", expectedMarker: 1),
            .soloWindow(.keep, token: "Private"), .finishDrag(token: "Private"),
        ]
        for command in commands {
            let name = DiagnosticOperation.running(command, source: .menu).name
            #expect(!name.contains("Private") && name.hasPrefix("command."))
            #expect(DiagnosticText.identifier(name) == name)
        }
    }

    @Test func outcomesFollowTheResult() {
        #expect(DiagnosticOutcome(.success) == .done)
        #expect(DiagnosticOutcome(.failure("No window")) == .refused)
        #expect(DiagnosticOutcome(.timeout("Busy")) == .timedOut)
        #expect(DiagnosticOutcome(CommandResult(ok: false, superseded: true)) == .superseded)
    }
}

@MainActor private final class RecordingBackend: DiagnosticsBackend {
    var calls: [String] = []
    func start() { calls.append("start") }
    func stop() { calls.append("stop") }
    func begin(_ operation: DiagnosticOperation) -> (@MainActor (DiagnosticOutcome) -> Void)? {
        calls.append("begin \(operation.name)")
        return { [weak self] in self?.calls.append("end \($0.rawValue)") }
    }
    func report(_ problem: DiagnosticProblem, errorDomain: String?, errorCode: Int?) {
        calls.append("\(problem.rawValue) \(errorDomain ?? "-") \(errorCode.map(String.init) ?? "-")")
    }
}

/// Serialised: `Diagnostics` is one per process.
@MainActor @Suite(.serialized) struct DiagnosticsTests {
    private struct PathError: LocalizedError {
        var errorDescription: String? { "/Users/sam/settings.json" }
    }

    /// What a public build does: nothing.
    @Test func recordsNothingWithoutABackend() {
        Diagnostics.begin(.launch)(.done)
        Diagnostics.report(.settingsSaveFailed, PathError())
        Diagnostics.finish()
    }

    @Test func recordsBetweenStartAndFinish() {
        let backend = RecordingBackend()
        Diagnostics.start(backend)
        Diagnostics.start(RecordingBackend())
        Diagnostics.begin(.ringSnap)(.refused)
        Diagnostics.finish()
        Diagnostics.finish()
        Diagnostics.begin(.ringSnap)(.done)
        #expect(backend.calls == ["start", "begin ring.snap", "end refused", "stop"])
    }

    @Test func passesOnAnErrorsCodeWithoutItsDescription() {
        let backend = RecordingBackend()
        Diagnostics.start(backend)
        defer { Diagnostics.finish() }
        Diagnostics.report(.settingsSaveFailed, NSError(domain: NSCocoaErrorDomain, code: 513, userInfo: [
            NSFilePathErrorKey: "/Users/sam/settings.json",
        ]))
        Diagnostics.report(.settingsSaveFailed, PathError())
        Diagnostics.report(.triggerBlocked)
        #expect(backend.calls[1] == "settings_save_failed NSCocoaErrorDomain 513")
        #expect(!backend.calls[2].contains("sam"))
        #expect(backend.calls[3] == "trigger_blocked - -")
    }
}
