import AppKit
import Sentry
import TesseraCore

/// Drives the app's own reporting against a server on this Mac. Every private value planted here holds "CANARY".
@main @MainActor
struct VerifyDiagnostics {
    static func main() {
        let arguments = CommandLine.arguments
        var configuration = SentryBackend.Configuration()
        configuration.dsn = arguments[2]
        configuration.environment = "development"
        configuration.folder = URL(filePath: arguments[3], directoryHint: .isDirectory)
        configuration.commandTraceRate = 1
        configuration.tags = ["sentry_test": "true"]
        // Long enough for a busy Mac: it only waits while something is still being sent.
        if arguments[1] != "forget" { configuration.quitWait = 20 }
        Diagnostics.backend = SentryBackend(configuration: configuration)

        switch arguments[1] {
        case "off":
            Diagnostics.setAllowed(false)
            exercise()
            precondition(!Diagnostics.send(feedback: "Off", replyTo: nil))
        case "report":
            Diagnostics.setAllowed(true)
            exercise()
            plantPrivateValues()
            precondition(Diagnostics.send(feedback: "The Ring is lovely", replyTo: "reply@example.com"))
            Diagnostics.finish()
        case "crash":
            Diagnostics.setAllowed(true)
            Diagnostics.begin(.ringSnap)(.done)
            SentrySDK.flush(timeout: 20)
            fatalError("CRASHED opening “CANARY title” at /Users/CANARY/My Files/a.json")
        case "relaunch":
            Diagnostics.setAllowed(true)
            // Crash reports from the last run are read and sent in the background.
            RunLoop.main.run(until: .now + 5)
            Diagnostics.finish()
        case "withdraw":
            Diagnostics.setAllowed(true)
            exercise()
            Diagnostics.setAllowed(false)
            RunLoop.main.run(until: .now + 1)
        case "forget":
            Diagnostics.setAllowed(true)
            exercise()
            SentrySDK.flush(timeout: 1)
            precondition(!files(in: configuration.folder).isEmpty, "Nothing was waiting to be sent")
            Diagnostics.setAllowed(false)
            precondition(files(in: configuration.folder).isEmpty, "Turning reports off left files")
            Diagnostics.setAllowed(true)
            Diagnostics.setAllowed(false)
        default:
            fatalError("Unknown step")
        }
    }

    private static func files(in folder: URL) -> [URL] {
        let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return all.filter { !$0.hasDirectoryPath }
    }

    private static func exercise() {
        Diagnostics.begin(.launch)(.done)
        Diagnostics.begin(.running(.applyLayout(name: "CANARY layout"), source: .menu))(.refused)
        Diagnostics.begin(.ringSnap)(.done)
        let error = NSError(domain: NSCocoaErrorDomain, code: 513, userInfo: [
            NSFilePathErrorKey: "/Users/CANARY/settings.json", NSLocalizedDescriptionKey: "CANARY description",
        ])
        Diagnostics.report(.settingsSaveFailed, error)
        Diagnostics.report(.settingsSaveFailed, error)
        Diagnostics.report(.updateStopped, NSError(domain: "CANARY domain", code: 7))
    }

    /// What a mistake elsewhere, or a later SDK, could add. None of it may leave.
    private static func plantPrivateValues() {
        SentrySDK.addBreadcrumb(Breadcrumb(level: .info, category: "CANARY"))
        let event = Event(level: .error)
        event.message = SentryMessage(formatted: "PLANTED \"CANARY title\"")
        event.extra = ["CANARY": "CANARY"]
        event.serverName = "CANARY"
        event.context = ["CANARY": ["a": "CANARY"], "device": ["name": "CANARY", "arch": "kept"]]
        let user = User(userId: "kept")
        user.email = "CANARY@example.com"
        event.user = user
        let exception = Exception(value: "Couldn't read /Users/CANARY/a b.json", type: "Planted")
        exception.mechanism = Mechanism(type: "generic")
        exception.mechanism?.data = ["CANARY": "CANARY"]
        event.exceptions = [exception]
        SentrySDK.capture(event: event)
    }
}
