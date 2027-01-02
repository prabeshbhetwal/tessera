import Foundation
import Sentry
import TesseraCore

/// The last look at every report before it leaves this Mac, crash reports from an earlier run included. It keeps a list
/// of what may go rather than what may not, so something a later SDK starts collecting stays out.
enum ReportScrubber {
    static let breadcrumbCategory = "tessera"

    private static let contexts: [String: Set<String>] = [
        "app": ["app_identifier", "app_name", "app_version", "app_build", "app_start_time", "app_memory", "build_type"],
        "device": ["arch", "family", "model", "model_id", "memory_size", "free_memory", "usable_memory", "thermal_state",
                   "low_power_mode", "processor_count"],
        "os": ["name", "version", "build", "kernel_version"],
        "trace": ["trace_id", "span_id", "parent_span_id", "op", "status", "origin", "sampled", "data"],
    ]

    static func scrub(_ event: Event) -> Event {
        event.serverName = nil
        event.request = nil
        event.extra = nil
        event.modules = nil
        event.user = user(id: event.user?.userId)
        event.context = event.context?.reduce(into: [:]) { kept, entry in
            guard let allowed = contexts[entry.key] else { return }
            kept[entry.key] = entry.value.filter { allowed.contains($0.key) }
        }
        // Free text, such as the reason macOS gives for a crash, can name a file or quote a title. Only Tessera's own names stay.
        if let message = event.message, DiagnosticProblem(rawValue: message.formatted) == nil { event.message = nil }
        event.breadcrumbs = event.breadcrumbs?.filter { $0.category == breadcrumbCategory }
        for exception in event.exceptions ?? [] {
            exception.value = nil
            exception.type = exceptionType(exception.type)
            exception.mechanism?.desc = nil
            exception.mechanism?.data = nil
            scrub(exception.stacktrace)
        }
        for thread in event.threads ?? [] {
            thread.name = nil
            scrub(thread.stacktrace)
        }
        scrub(event.stacktrace)
        for image in event.debugMeta ?? [] { image.codeFile = image.codeFile.map(DiagnosticText.fileName) }
        return event
    }

    /// The random ID for this copy of Tessera, and nothing else about who is using it. Sentry looks up the city of any
    /// report that arrives without a location, even when told not to keep the IP address, so every report says something.
    static func user(id: String?) -> User {
        let user = User()
        user.userId = id
        let location = Geo()
        location.region = "Not collected"
        user.geo = location
        return user
    }

    /// An exception can be given any name, and macOS's crash text can end up here too. Only the usual kinds stay.
    private static func exceptionType(_ type: String?) -> String {
        let usual = #"^(EXC_[A-Z_]+|SIG[A-Z0-9]+|NS[A-Za-z]*Exception|C\+\+ Exception|(Fatal )?App Hang(ing| Fully Blocked| Non Fully Blocked))$"#
        guard let type, type.range(of: usual, options: .regularExpression) != nil else { return "Other" }
        return type
    }

    private static func scrub(_ stacktrace: SentryStacktrace?) {
        for frame in stacktrace?.frames ?? [] {
            frame.package = frame.package.map(DiagnosticText.fileName)
            frame.fileName = frame.fileName.map(DiagnosticText.fileName)
            frame.vars = nil
        }
    }
}
