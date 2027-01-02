import Foundation
import Testing
@testable import TesseraCore

@Suite struct DiagnosticTextTests {
    @Test(arguments: [
        ("Can't open “Budget 2026 — Final”", "Can't open <text>"),
        ("couldn't read \"My Notes\" today", "couldn't read <text> today"),
        ("no window called \"Payslip", "no window called <text>"),
        ("The file ‘secret plan.txt’ is gone", "The file <text> is gone"),
        ("The file 'secret plan.txt' is gone", "The file <text> is gone"),
        ("failed for /Users/sam/Desktop/My Folder/a.json", "failed for <path>"),
        ("failed for ~/Desktop/a b.json", "failed for <path>"),
        ("file:///Users/sam/a%20b.json refused", "<link> refused"),
        ("see https://example.com/a?token=1 now", "see <link> now"),
        ("write to sam@example.com please", "write to <email> please"),
        ("first /Volumes/Sam's Disk/x\nsecond line", "first <path>\nsecond line"),
    ])
    func removesWhatCouldIdentifySomeone(text: String, expected: String) {
        #expect(DiagnosticText.redacted(text) == expected)
    }

    @Test(arguments: [
        "Tessera/App/Coordinator.swift:120: Fatal error: Index out of range",
        "-[NSWindow setFrame:]: unrecognized selector sent to instance 0x600003a1c000",
        "*** Assertion failure in -[NSMenu itemAtIndex:], NSMenu.m:1024",
    ])
    func keepsWhatExplainsACrash(text: String) {
        #expect(DiagnosticText.redacted(text) == text)
    }

    @Test func shortensLongText() {
        let result = DiagnosticText.redacted(String(repeating: "a", count: 5_000))
        #expect(result.count == DiagnosticText.limit + 1)
    }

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
    func stop(forgetting: Bool) { calls.append(forgetting ? "forget" : "stop") }
    func begin(_ operation: DiagnosticOperation) -> (@MainActor (DiagnosticOutcome) -> Void)? {
        calls.append("begin \(operation.name)")
        return { [weak self] in self?.calls.append("end \($0.rawValue)") }
    }
    func report(_ problem: DiagnosticProblem, errorDomain: String?, errorCode: Int?) {
        calls.append("\(problem.rawValue) \(errorDomain ?? "-") \(errorCode.map(String.init) ?? "-")")
    }
    func send(feedback: String, replyTo: String?) { calls.append("feedback \(feedback) \(replyTo ?? "-")") }
}

/// Serialised: `Diagnostics` is one per process.
@MainActor @Suite(.serialized) struct DiagnosticsConsentTests {
    private func withBackend(_ body: (RecordingBackend) -> Void) {
        let backend = RecordingBackend()
        Diagnostics.backend = backend
        defer {
            Diagnostics.setAllowed(false)
            Diagnostics.backend = nil
        }
        body(backend)
    }

    private struct PathError: LocalizedError {
        var errorDescription: String? { "/Users/sam/settings.json" }
    }

    @Test func recordsNothingUntilAllowed() {
        withBackend { backend in
            Diagnostics.setAllowed(false)
            Diagnostics.begin(.launch)(.done)
            Diagnostics.report(.settingsSaveFailed, PathError())
            #expect(!Diagnostics.send(feedback: "Hello", replyTo: nil))
            Diagnostics.finish()
            #expect(backend.calls.isEmpty)
        }
    }

    @Test func startsOnceAndForgetsWhenTurnedOff() {
        withBackend { backend in
            Diagnostics.setAllowed(true)
            Diagnostics.setAllowed(true)
            Diagnostics.begin(.ringSnap)(.refused)
            Diagnostics.setAllowed(false)
            Diagnostics.begin(.ringSnap)(.done)
            #expect(backend.calls == ["start", "begin ring.snap", "end refused", "forget"])
        }
    }

    @Test func quittingKeepsWhatIsWaiting() {
        withBackend { backend in
            Diagnostics.setAllowed(true)
            Diagnostics.finish()
            Diagnostics.finish()
            #expect(backend.calls == ["start", "stop"])
        }
    }

    @Test func passesOnAnErrorsCodeWithoutItsDescription() {
        withBackend { backend in
            Diagnostics.setAllowed(true)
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

    @Test func trimsFeedbackAndRefusesABlankMessage() {
        withBackend { backend in
            Diagnostics.setAllowed(true)
            #expect(!Diagnostics.send(feedback: " \n ", replyTo: "sam@example.com"))
            #expect(Diagnostics.send(feedback: " Hi \n", replyTo: "  "))
            #expect(backend.calls == ["start", "feedback Hi -"])
        }
    }
}
