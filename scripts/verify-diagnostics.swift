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
        configuration.quitWait = 20

        switch arguments[1] {
        case "off":
            exercise()
        case "report":
            Diagnostics.start(SentryBackend(configuration: configuration))
            exercise()
            plantPrivateValues()
            Diagnostics.finish()
        case "crash":
            Diagnostics.start(SentryBackend(configuration: configuration))
            Diagnostics.begin(.ringSnap)(.done)
            SentrySDK.flush(timeout: 20)
            Thread.current.name = "CANARY"
            fatalError("Couldn't open CANARY payroll.csv")
        case "exception":
            Diagnostics.start(SentryBackend(configuration: configuration))
            NSException(name: NSExceptionName("CANARY payroll.csv"), reason: "CANARY: reason", userInfo: ["CANARY": "CANARY"]).raise()
        case "relaunch":
            Diagnostics.start(SentryBackend(configuration: configuration))
            // Crash reports from the last run are read and sent in the background.
            RunLoop.main.run(until: .now + 5)
            Diagnostics.finish()
        default:
            fatalError("Unknown step")
        }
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
        event.message = SentryMessage(formatted: "CANARY title")
        event.extra = ["CANARY": "CANARY"]
        event.serverName = "CANARY"
        event.context = ["CANARY": ["a": "CANARY"], "device": ["name": "CANARY", "arch": "kept"]]
        let user = User(userId: "kept")
        user.email = "CANARY@example.com"
        event.user = user
        let exception = Exception(value: "Couldn't read CANARY b.json", type: "NSPlantedException")
        exception.mechanism = Mechanism(type: "generic")
        exception.mechanism?.data = ["CANARY": "CANARY"]
        event.exceptions = [exception]
        SentrySDK.capture(event: event)
    }
}
