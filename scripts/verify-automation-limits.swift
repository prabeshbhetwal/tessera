import Darwin
import Foundation
import TesseraCore

/// Stands in for commands that stall before, or finish after, their point of no return.
@MainActor private final class StallingExecutor: CommandExecuting {
    var changed = false
    var sawCancellation = false
    var finished = false

    func execute(_ command: Command, source: CommandSource) async -> CommandResult {
        (changed, sawCancellation, finished) = (false, false, false)
        defer { finished = true }
        switch command {
        case .undo: // Waiting on a slow app before anything has moved.
            try? await Task.sleep(for: .seconds(3))
        case .openSettings: // A call that can't be interrupted, on the main actor.
            usleep(400_000)
        case .explain: // Already changing things: must be left to finish.
            guard CommandCommit.current?.begin() == true else { return .failure("not started") }
            changed = true
            do { try await Task.sleep(for: .milliseconds(500)) } catch { sawCancellation = true }
            return .success
        default: return .success
        }
        sawCancellation = Task.isCancelled
        guard CommandCommit.current?.begin() == true else { return .failure("stopped") }
        changed = true
        return .success
    }
}

extension VerifyAutomation {
    @MainActor static func verifySocketLimits() async throws {
        let directory = URL(fileURLWithPath: "/tmp/tsr-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory); CommandBridge.executor = nil }
        let url = directory.appendingPathComponent("tessera.sock")
        try await verifyTimedOutCommands(at: url)
        try await verifyBusyReplies(at: url)
        try await verifyRelaunch(at: url)
    }

    @MainActor private static func verifyTimedOutCommands(at url: URL) async throws {
        let executor = StallingExecutor()
        CommandBridge.executor = executor
        let server = SocketServer(url: url, limits: .init(execution: .milliseconds(150)))
        server.start()
        defer { server.stop() }
        func send(_ command: Command) async throws -> CommandResult {
            let payload = try JSONEncoder().encode(command) + Data([10])
            return try await Task.detached { try request(payload, path: url.path, endRequest: false) }.value
        }
        for (command, cancelled) in [(Command.undo, true), (.openSettings, true)] {
            let result = try await send(command)
            guard !result.ok, result.errorCode == CommandResult.timeoutErrorCode,
                  result.message?.contains("before it changed anything") == true else {
                throw Failure(message: "A stalled command was not reported as stopped: \(result)")
            }
            try await waitUntil("the stopped command to end") { executor.finished }
            guard !executor.changed, executor.sawCancellation == cancelled else {
                throw Failure(message: "A command that timed out before its first change went on to change something")
            }
        }
        let late = try await send(.explain)
        guard !late.ok, late.errorCode == CommandResult.timeoutErrorCode,
              late.message?.contains("Check the result") == true, executor.changed, !executor.finished else {
            throw Failure(message: "A command already making changes was not reported as still running: \(late)")
        }
        try await waitUntil("the committed command to finish") { executor.finished }
        guard !executor.sawCancellation else { throw Failure(message: "A committed command was cancelled part way") }
        guard try await send(.listDisplays).ok else { throw Failure(message: "The server stopped answering after timeouts") }
        print("PASS: A timeout stops a command that has changed nothing and leaves a committed one to finish")
    }

    @MainActor private static func verifyBusyReplies(at url: URL) async throws {
        let server = SocketServer(url: url, limits: .init(connections: 2, request: .seconds(4)))
        server.start()
        defer { server.stop() }
        let path = url.path
        let idle = try (0..<2).map { _ in try open(path) }
        try await Task.sleep(for: .milliseconds(50))
        // Clients that send nothing and read late: each refusal must still cost the server no waiting work.
        let clock = ContinuousClock(), begin = clock.now
        let before = threadCount()
        var peak = before
        for _ in 0..<20 {
            let burst = try (0..<10).map { _ in try open(path) }
            peak = max(peak, threadCount())
            for fd in burst {
                guard case let .line(line) = SocketLine.read(from: fd, limit: 4096, until: .now + .seconds(2)),
                      let result = try? JSONDecoder().decode(CommandResult.self, from: line),
                      !result.ok, result.message?.contains("busy") == true else {
                    throw Failure(message: "A connection past the limit got no busy answer")
                }
                close(fd)
            }
        }
        let took = clock.now - begin
        guard took < .seconds(2), peak - before <= 4 else {
            throw Failure(message: "Refusing 200 connections took \(took) and \(peak - before) more threads")
        }
        idle.forEach { close($0) }
        try await Task.sleep(for: .milliseconds(100))
        let payload = try JSONEncoder().encode(Command.listDisplays) + Data([10])
        guard try await Task.detached(operation: { try request(payload, path: path, endRequest: true) }).value.ok else {
            throw Failure(message: "The server did not recover once its connections closed")
        }
        print("PASS: 200 connections past the limit are refused in \(took) with \(max(0, peak - before)) extra threads")
    }

    @MainActor private static func verifyRelaunch(at url: URL) async throws {
        // The copy being replaced holds the directory lock for a moment.
        let lock = Darwin.open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure(message: "Fixture could not take the lock") }
        defer { close(lock) }
        let next = SocketServer(url: url)
        next.start()
        guard !next.isListening else { throw Failure(message: "A server started without the directory lock") }
        try await Task.sleep(for: .milliseconds(120))
        flock(lock, LOCK_UN)
        try await waitUntil("the relaunched server to listen") { next.isListening }

        // It still listens when a third copy starts: the third waits, and takes over only once `next` has let go.
        let third = SocketServer(url: url)
        third.start()
        try await Task.sleep(for: .milliseconds(120))
        guard next.isListening, !third.isListening else { throw Failure(message: "Two servers claimed one socket") }
        next.stop()
        try await waitUntil("the third server to take over") { third.isListening }
        next.stop()
        var file = stat()
        guard lstat(url.path, &file) == 0 else { throw Failure(message: "The replaced server removed its successor's socket") }

        // A copy that stays gives the newcomer a bounded wait, then a failure; its socket is untouched.
        let refused = SocketServer(url: url, retryDelays: [.milliseconds(20), .milliseconds(20)])
        refused.start()
        try await waitUntil("the bounded retry to give up") { SocketServer.lastFailureMessage != nil }
        var kept = stat()
        guard !refused.isListening, third.isListening, lstat(url.path, &kept) == 0, kept.st_ino == file.st_ino else {
            throw Failure(message: "A bounded retry replaced a live server")
        }

        // Quitting while waiting must not start a server later.
        let quitting = SocketServer(url: url, retryDelays: [.milliseconds(50)])
        quitting.start()
        quitting.stop()
        third.stop()
        try await Task.sleep(for: .milliseconds(150))
        guard !quitting.isListening, lstat(url.path, &kept) != 0 else {
            throw Failure(message: "A server stopped during its retry still started")
        }
        // A full backlog refuses connections just as a dead socket does; the lock still says who is alive.
        let stalled = url.deletingLastPathComponent().appendingPathComponent("stalled.sock")
        let owner = try SocketEndpoint.listen(at: stalled)
        defer { owner.release(); close(owner.listener) }
        var queued: [Int32] = []
        while queued.count < 1_000, case let .connected(fd) = UnixSocket.connect(to: stalled.path, until: .now + .seconds(1)) {
            queued.append(fd)
        }
        defer { queued.forEach { close($0) } }
        guard queued.count < 1_000, (try? SocketEndpoint.listen(at: stalled)) == nil, lstat(stalled.path, &kept) == 0 else {
            throw Failure(message: "A live server with a full backlog was replaced")
        }
        guard SocketServer.relaunchRetryDelays.reduce(.zero, +) < .seconds(5) else {
            throw Failure(message: "The relaunch retry is not bounded to five seconds")
        }
        print("PASS: A relaunch waits out a held lock or a live socket, within a bound and never beside another server")
    }

    @MainActor static func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Failure(message: "Timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func open(_ path: String) throws -> Int32 {
        guard case let .connected(fd) = UnixSocket.connect(to: path, until: .now + .seconds(2)) else {
            throw Failure(message: "A fixture client could not connect")
        }
        return fd
    }

    private static func threadCount() -> Int {
        var threads: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &threads, &count) == KERN_SUCCESS, let threads else { return 0 }
        for index in 0..<Int(count) { mach_port_deallocate(mach_task_self_, threads[index]) }
        vm_deallocate(mach_task_self_, vm_address_t(bitPattern: threads), vm_size_t(count) * vm_size_t(MemoryLayout<thread_t>.size))
        return Int(count)
    }
}
