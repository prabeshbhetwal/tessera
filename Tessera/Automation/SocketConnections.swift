import Darwin
import Foundation
import os
import TesseraCore

/// Accepts CLI connections and answers each one: one request line (`Command` JSON) → one response line
/// (`CommandResult` JSON), then close.
final class SocketConnections: Sendable {
    struct Limits: Sendable {
        var connections = 8
        var request: Duration = .seconds(5)
        var start: Duration = .seconds(5)
        var execution: Duration = .seconds(45)
        var response: Duration = .seconds(5)
    }

    private static let acceptQueue = DispatchQueue(label: "com.prabeshbhetwal.Tessera.socket")
    private static let connectionQueue = DispatchQueue(
        label: "com.prabeshbhetwal.Tessera.socket.connection", qos: .userInitiated, attributes: .concurrent)
    private static let busy = responseLine(.failure("Tessera is busy. Try again."))

    private let limits: Limits
    private let inFlight = OSAllocatedUnfairLock(initialState: 0)

    init(limits: Limits) { self.limits = limits }

    /// Serves `listener` until the returned source is cancelled, which closes it.
    /// This type stays off the main actor: handlers formed in a @MainActor method inherit its isolation and trap when
    /// Dispatch runs them on `acceptQueue`.
    func serve(_ listener: Int32) -> any DispatchSourceRead {
        let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: Self.acceptQueue)
        source.setEventHandler { self.acceptPending(on: listener) }
        source.setCancelHandler { close(listener) }
        source.resume()
        return source
    }

    private func acceptPending(on listener: Int32) {
        // Yield the accept queue between batches so a sustained stream also lets cancellation run.
        for _ in 0..<16 {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return } // EAGAIN: drained
            guard fcntl(client, F_SETFD, FD_CLOEXEC) == 0, UnixSocket.peerIsCurrentUser(client) else {
                close(client)
                continue
            }
            let admitted = inFlight.withLock { count in
                guard count < limits.connections else { return false }
                count += 1
                return true
            }
            guard admitted else {
                Self.refuse(client)
                continue
            }
            let deadline = ContinuousClock.now + limits.request
            Self.connectionQueue.async { self.handle(client, deadline: deadline) }
        }
    }

    /// Costs one nonblocking send, whatever the client does, so a burst past the limit queues no work and holds no
    /// thread. The short line always fits a new connection's empty buffer.
    private static func refuse(_ client: Int32) {
        _ = busy.withUnsafeBytes { send(client, $0.baseAddress, $0.count, MSG_DONTWAIT | MSG_NOSIGNAL) }
        close(client)
    }

    private func handle(_ fd: Int32, deadline: ContinuousClock.Instant) {
        let line: Data
        switch SocketLine.read(from: fd, limit: SocketLine.requestLimit, until: deadline) {
        case .line(let data):
            line = data
        case .timedOut:
            reply(.timeout("Tessera timed out waiting for the complete request. The command did not run."), to: fd)
            return
        case .incomplete, .oversized:
            reply(.failure("Empty, incomplete or oversized request."), to: fd)
            return
        }
        guard let command = try? JSONDecoder().decode(Command.self, from: line) else {
            reply(.failure("Invalid request: not a Tessera command."), to: fd)
            return
        }
        run(command) { result in Self.connectionQueue.async { self.reply(result, to: fd) } }
    }

    /// Calls `answer` exactly once: with the command's result, or when it doesn't start or finish in time.
    private func run(_ command: Command, answer: @escaping @Sendable (CommandResult) -> Void) {
        let startDeadline = ContinuousClock.now + limits.start
        let notStarted = OSAllocatedUnfairLock(initialState: true)
        let unanswered = OSAllocatedUnfairLock(initialState: true)
        let expired = CommandResult.timeout("Tessera was busy and didn't start the command. Try again.")
        let finish: @Sendable (CommandResult) -> Void = { result in
            guard Self.claim(unanswered) else { return }
            answer(result)
        }
        let expiry = Task.detached {
            do { try await Task.sleep(until: startDeadline, clock: .continuous) } catch { return }
            guard Self.claim(notStarted) else { return }
            finish(expired)
        }
        Task { @MainActor [limits] in
            guard Self.claim(notStarted) else { return }
            expiry.cancel()
            guard ContinuousClock.now < startDeadline else { finish(expired); return }
            let commit = CommandCommit()
            let execution = Task { @MainActor in
                await CommandCommit.$current.withValue(commit) { await CommandBridge.execute(command) }
            }
            // Off the main actor, so it also settles a command that is keeping the main actor busy.
            let watchdog = Task.detached {
                do { try await Task.sleep(for: limits.execution, clock: .continuous) } catch { return }
                if commit.cancel() {
                    finish(.timeout("Tessera took too long and stopped the command before it changed anything. Try again."))
                    execution.cancel()
                } else {
                    finish(.timeout("Tessera is taking too long to finish the command. Check the result before running it again."))
                }
            }
            let result = await execution.value
            watchdog.cancel()
            finish(result)
        }
    }

    /// The deadline task and the executor contend for ownership of this connection.
    private static func claim(_ available: OSAllocatedUnfairLock<Bool>) -> Bool {
        available.withLock { value in
            defer { value = false }
            return value
        }
    }

    private func reply(_ result: CommandResult, to fd: Int32) {
        _ = SocketLine.write(Self.responseLine(result), to: fd, until: .now + limits.response)
        close(fd)
        inFlight.withLock { $0 -= 1 }
    }

    private static func responseLine(_ result: CommandResult) -> Data {
        guard var data = try? JSONEncoder().encode(result) else { return Data() }
        if data.count > SocketLine.responseLimit {
            guard let failure = try? JSONEncoder().encode(CommandResult.failure("Tessera's response was too large.")) else {
                return Data()
            }
            data = failure
        }
        data.append(UInt8(ascii: "\n"))
        return data
    }
}
