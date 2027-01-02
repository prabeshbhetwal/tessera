import Foundation
// Sentry keeps `metrics` in a shared variable that Swift 6 can't check. Nothing here or in Sentry replaces it.
@preconcurrency import Sentry
import TesseraCore

/// Sends Tessera's opt-in reports to Sentry. The SDK stays off until `Diagnostics` starts it, and its automatic capture
/// of network calls, files, clicks and screens is off: reports hold what Tessera records here, crashes and hangs.
/// Only this folder imports Sentry, so the native checks compile the rest of the app without it.
@MainActor
final class SentryBackend: DiagnosticsBackend {
    struct Configuration: Sendable {
        /// Public by design: it only lets a report be sent.
        var dsn = "https://8b115d923dc05ae448c024bb99d7e834@o4512543938969600.ingest.us.sentry.io/4512621620035584"
        #if DEBUG
        var environment = "development"
        #else
        var environment = "production"
        #endif
        /// A folder of its own, so turning reports off can clear all of it.
        var folder = URL.cachesDirectory
            .appending(path: Bundle.main.bundleIdentifier ?? "com.prabeshbhetwal.Tessera", directoryHint: .isDirectory)
            .appending(path: "Diagnostics", directoryHint: .isDirectory)
        /// The share of commands traced in detail. Every command is still counted and timed.
        var commandTraceRate = 0.1
        /// Quitting waits at most this long for the last reports. Any left over go out next time.
        var quitWait: TimeInterval = 0.5
        var tags: [String: String] = [:]
    }

    private let configuration: Configuration
    private var dayObserver: (any NSObjectProtocol)?
    /// One report for each distinct problem a day: a failing disk would otherwise send one for every edit.
    private var reported: Set<String> = []

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    func start() {
        let options = Options()
        Self.configure(options, with: configuration)
        ReportGate.setOpen(true)
        SentrySDK.start(options: options)
        reported = []
        // Sentry's own sessions follow the app coming to the front, which a menu bar app rarely does. Count each launch
        // and each day it stays open instead, so "crash-free" means something.
        SentrySDK.startSession()
        dayObserver = NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { [weak self] in
                self?.reported = []
                SentrySDK.startSession()
            }
        }
    }

    func stop(forgetting: Bool) {
        if let dayObserver { NotificationCenter.default.removeObserver(dayObserver) }
        dayObserver = nil
        if forgetting { ReportGate.setOpen(false) }
        SentrySDK.endSession()
        SentrySDK.close()
        if forgetting { Self.removeFiles(in: configuration.folder) }
    }

    func begin(_ operation: DiagnosticOperation) -> (@MainActor (DiagnosticOutcome) -> Void)? {
        let began = ContinuousClock.now
        let trace = SentrySDK.startTransaction(name: operation.name, operation: operation.group)
        return { outcome in
            let milliseconds = (ContinuousClock.now - began) / .milliseconds(1)
            var attributes = ["outcome": outcome.rawValue]
            if case .command(let name, let source) = operation {
                attributes["command"] = name
                attributes["source"] = source.rawValue
            }
            for (key, value) in attributes { trace.setTag(value: value, key: key) }
            trace.finish(status: outcome.status)
            SentrySDK.metrics.distribution("\(operation.group).duration", value: milliseconds,
                                           options: SentryMetricOptions(unit: .millisecond, attributes: attributes))
            let crumb = Breadcrumb(level: .info, category: ReportScrubber.breadcrumbCategory)
            crumb.message = operation.name
            for (key, value) in attributes { crumb.setData(value: value, key: key) }
            SentrySDK.addBreadcrumb(crumb)
        }
    }

    func report(_ problem: DiagnosticProblem, errorDomain: String?, errorCode: Int?) {
        let code = errorCode.map(String.init)
        guard reported.insert([problem.rawValue, errorDomain ?? "", code ?? ""].joined(separator: " ")).inserted else { return }
        var details = ["problem": problem.rawValue]
        details["error_domain"] = errorDomain
        details["error_code"] = code
        SentrySDK.metrics.count("problem", value: 1, options: SentryMetricOptions(attributes: details))
        guard problem.needsAttention else {
            SentrySDK.logger.warn(problem.rawValue, attributes: details)
            return
        }
        let event = Event(level: .error)
        event.message = SentryMessage(formatted: problem.rawValue)
        event.fingerprint = [problem.rawValue, errorDomain ?? "", code ?? ""]
        if problem.losesData { details["data_loss"] = "true" }
        event.tags = details
        SentrySDK.capture(event: event)
    }

    func send(feedback: String, replyTo: String?) {
        // `beforeSend` doesn't see feedback, so say here that it has no location. It goes without the random ID too.
        SentrySDK.setUser(ReportScrubber.user(id: nil))
        defer { SentrySDK.setUser(nil) }
        SentrySDK.capture(feedback: SentryFeedback(message: feedback, name: nil, email: replyTo, source: .custom))
    }

    /// Off the main actor: Sentry runs the callbacks set here on its own queues.
    nonisolated private static func configure(_ options: Options, with configuration: Configuration) {
        options.dsn = configuration.dsn
        options.environment = configuration.environment
        options.urlSession = ReportGate.session()
        options.cacheDirectoryPath = configuration.folder.path(percentEncoded: false)
        options.shutdownTimeInterval = configuration.quitWait

        options.sendDefaultPii = false
        options.enableSwizzling = false
        options.enableAutoBreadcrumbTracking = false
        options.enableAutoPerformanceTracing = false
        options.enableAutoSessionTracking = false
        options.enableNetworkBreadcrumbs = false
        options.enableNetworkTracking = false
        options.enableCaptureFailedRequests = false
        options.enableFileIOTracing = false
        options.enableDataSwizzling = false
        options.enableCoreDataTracing = false
        options.tracePropagationTargets = []

        options.enableCrashHandler = true
        options.enableAppHangTracking = true
        // macOS's own reports of hangs, heavy processor use and heavy disk writes.
        options.enableMetricKit = true

        let rate = NSNumber(value: configuration.commandTraceRate)
        options.tracesSampler = { $0.transactionContext.name == DiagnosticOperation.launch.name ? 1 : rate }
        options.beforeSend = { ReportScrubber.scrub($0) }
        options.beforeBreadcrumb = { $0.category == ReportScrubber.breadcrumbCategory ? $0 : nil }
        options.initialScope = { scope in
            for (key, value) in configuration.tags { scope.setTag(value: value, key: key) }
            return scope
        }
    }

    /// Clears files but keeps the folders: the crash handler still points at them if reports go back on before a relaunch.
    private static func removeFiles(in folder: URL) {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        for case let file as URL in files
        where (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

private extension DiagnosticOperation {
    /// What metrics and traces are grouped under.
    var group: String {
        switch self {
        case .launch: "launch"
        case .command: "command"
        case .ringSnap: "ring.snap"
        }
    }
}

private extension DiagnosticOutcome {
    var status: SentrySpanStatus {
        switch self {
        case .done: .ok
        case .refused: .failedPrecondition
        case .superseded: .cancelled
        case .timedOut: .deadlineExceeded
        }
    }
}
