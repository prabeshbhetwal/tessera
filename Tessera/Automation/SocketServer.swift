import Foundation
import os

/// Unix-domain socket the `tessera` CLI talks to (M2 spec §5). `SocketEndpoint` owns the file, `SocketConnections` the
/// conversations.
@MainActor
final class SocketServer {
    static var defaultURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Tessera", isDirectory: true)
            .appendingPathComponent("tessera.sock")
    }

    /// Waits between attempts while the copy being replaced lets go: under five seconds in all.
    static let relaunchRetryDelays: [Duration] = [50, 100, 200, 400, 800, 1_600, 1_600].map { .milliseconds($0) }

    private let url: URL?
    private let retryDelays: [Duration]
    private let connections: SocketConnections
    private var source: (any DispatchSourceRead)?
    private var claim: SocketEndpoint.Claim?
    private var retry: Task<Void, Never>?
    var isListening: Bool { source != nil }
    static private(set) var lastFailureMessage: String?
    private static let log = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "socket")

    init(url: URL? = SocketServer.defaultURL, limits: SocketConnections.Limits = .init(),
         retryDelays: [Duration] = SocketServer.relaunchRetryDelays) {
        self.url = url
        self.retryDelays = retryDelays
        connections = SocketConnections(limits: limits)
    }

    /// Listens now, or retries for a few seconds when another copy of Tessera still holds the socket.
    func start() {
        guard source == nil, retry == nil else { return }
        guard let url else {
            Self.log.fault("no Application Support directory; CLI socket disabled")
            Self.lastFailureMessage = "Tessera couldn’t open its Application Support folder, so the command-line tool is unavailable."
            return
        }
        guard let error = listen(at: url) else { return }
        guard SocketEndpoint.isContention(error), !retryDelays.isEmpty else { fail(error); return }
        Self.log.notice("CLI socket is held by another copy of Tessera; retrying")
        retry = Task { [weak self, retryDelays] in
            var last = error
            for delay in retryDelays {
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard let error = self.listen(at: url) else { self.retry = nil; return }
                last = error
                guard SocketEndpoint.isContention(error) else { break }
            }
            self?.retry = nil
            self?.fail(last)
        }
    }

    func stop() {
        retry?.cancel()
        retry = nil
        // Only the instance that is listening owns the socket file; a second launch quitting must not remove it.
        source?.cancel()
        source = nil
        claim?.release()
        claim = nil
    }

    /// Nil once listening, otherwise why not.
    private func listen(at url: URL) -> (any Error)? {
        do {
            let claim = try SocketEndpoint.listen(at: url)
            self.claim = claim
            source = connections.serve(claim.listener)
            Self.lastFailureMessage = nil
            return nil
        } catch {
            return error
        }
    }

    private func fail(_ error: any Error) {
        Self.lastFailureMessage = "The command-line tool couldn’t connect to Tessera’s settings folder. Check folder permissions and reopen Tessera."
        Self.log.error("CLI socket failed: \(error.localizedDescription, privacy: .private)")
    }
}
