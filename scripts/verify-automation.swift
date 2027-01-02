import Darwin
import Foundation
import TesseraCore

@MainActor private final class TestExecutor: CommandExecuting {
    var calls = 0
    func execute(_ command: Command, source: CommandSource) async -> CommandResult {
        calls += 1
        return .success
    }
}

@main struct VerifyAutomation {
    struct Failure: Error { let message: String }

    @MainActor static func main() async {
        do {
            try await verify()
            try await verifySocketLimits()
            try await verifyCLI(CommandLine.arguments.dropFirst())
            print("PASS: CLI socket ownership, framing, size limit, timeouts and command source policy.")
        } catch {
            FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
            exit(1)
        }
    }

    @MainActor private static func verify() async throws {
        let directory = URL(fileURLWithPath: "/tmp/tessera-socket-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let tool = directory.appendingPathComponent("tessera")
        let target = directory.appendingPathComponent("new")
        let old = directory.appendingPathComponent("old")
        let contents = Data("user file".utf8)
        try contents.write(to: tool)
        for expected in [nil, old.path] {
            do {
                try CLIInstaller.updateLink(at: tool, expected: expected, target: target)
                throw Failure(message: "CLI installation replaced a foreign file")
            } catch CLIInstaller.InstallError.occupied { }
            guard try Data(contentsOf: tool) == contents else { throw Failure(message: "CLI path lost its contents") }
        }
        let alias = directory.appendingPathComponent("alias")
        try CLIInstaller.updateLink(at: alias, expected: nil, target: old)
        try CLIInstaller.updateLink(at: alias, expected: old.path, target: target)
        guard try FileManager.default.destinationOfSymbolicLink(atPath: alias.path) == target.path else {
            throw Failure(message: "Could not repoint the old CLI link")
        }
        try CLIInstaller.updateLink(at: alias, expected: target.path, target: nil)
        print("PASS: CLI install and retarget preserve unexpected occupants")
        let url = directory.appendingPathComponent("tessera.sock")
        let executor = TestExecutor()
        CommandBridge.executor = nil
        let starting = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            CommandBridge.executor = executor
        }
        let started = await CommandBridge.execute(.listDisplays)
        await starting.value
        guard started.ok else { throw Failure(message: "Cold-start command was rejected before executor became ready") }
        executor.calls = 0
        print("PASS: Cold-start commands wait for the executor")

        // Regression (#5): a cancelled startup command must not execute even if cancellation races with executor readiness.
        CommandBridge.executor = nil
        let cancelledRace = Task { @MainActor in
            await CommandBridge.execute(.listDisplays)
        }
        try? await Task.sleep(for: .milliseconds(20))
        cancelledRace.cancel()
        // Set executor synchronously before onCancel's MainActor task runs so resumeAllWaiters() wakes the waiter.
        CommandBridge.executor = executor
        let cancelledRaceResult = await cancelledRace.value
        guard !cancelledRaceResult.ok, executor.calls == 0 else {
            throw Failure(message: "Cancelled startup command executed after racing with executor readiness")
        }

        CommandBridge.executor = nil
        let cancelledWait = Task { @MainActor in
            await CommandBridge.execute(.listDisplays)
        }
        try? await Task.sleep(for: .milliseconds(20))
        cancelledWait.cancel()
        let cancelledWaitResult = await cancelledWait.value
        CommandBridge.executor = executor
        guard !cancelledWaitResult.ok, executor.calls == 0 else {
            throw Failure(message: "Cancelled startup command did not abort cleanly before executor became ready")
        }

        CommandBridge.executor = nil
        let preCancelled = Task { @MainActor in
            await CommandBridge.execute(.listDisplays)
        }
        preCancelled.cancel()
        CommandBridge.executor = executor
        let preCancelledResult = await preCancelled.value
        guard !preCancelledResult.ok, executor.calls == 0 else {
            throw Failure(message: "Pre-cancelled startup command executed once executor became ready")
        }
        print("PASS: Cancelled startup commands do not execute after executor becomes ready")

        let fileCommands: [Command] = [.importSettings(path: "/unused.json"), .exportSettings(path: "/unused.json")]
        for command in fileCommands {
            let shortcut = await CommandBridge.execute(command, source: .hotkey)
            guard !shortcut.ok, executor.calls == 0 else {
                throw Failure(message: "A shortcut file command reached the executor")
            }
        }
        for command in fileCommands {
            let automation = await CommandBridge.execute(command, source: .automation)
            guard automation.ok else { throw Failure(message: "An explicit automation file command was refused") }
        }
        guard executor.calls == fileCommands.count else { throw Failure(message: "Automation file commands were not passed through") }
        executor.calls = 0
        print("PASS: File commands require an explicit automation surface")

        let occupied = directory.appendingPathComponent("occupied.sock")
        let marker = Data("keep this file".utf8)
        try marker.write(to: occupied, options: .withoutOverwriting)
        let blocked = SocketServer(url: occupied)
        blocked.start()
        blocked.stop()
        guard try Data(contentsOf: occupied) == marker else {
            throw Failure(message: "A regular file at the socket path was modified")
        }
        let server = SocketServer(url: url)
        server.start()
        defer { server.stop(); CommandBridge.executor = nil }
        var original = stat()
        guard lstat(url.path, &original) == 0 else { throw Failure(message: "Socket was not created") }
        let duplicate = SocketServer(url: url)
        duplicate.start()
        duplicate.stop()
        var retained = stat()
        guard lstat(url.path, &retained) == 0, retained.st_ino == original.st_ino, retained.st_dev == original.st_dev else {
            throw Failure(message: "A second server replaced the live socket")
        }

        let command = try JSONEncoder().encode(Command.listDisplays)
        let limit = SocketLine.requestLimit
        let cases: [(String, Data, Bool)] = [
            ("valid", command + Data([10]), true),
            ("at limit", command + Data(repeating: 32, count: limit - command.count) + Data([10]), true),
            ("over limit with newline", command + Data(repeating: 32, count: limit + 1 - command.count) + Data([10]), false),
            ("malformed", Data("not JSON\n".utf8), false),
            ("empty", Data(), false),
            ("valid EOF", command, true)
        ]
        for (name, payload, expected) in cases {
            let result = try await Task.detached { try request(payload, path: url.path, endRequest: true) }.value
            guard result.ok == expected, result.errorCode == nil else {
                throw Failure(message: "\(name): expected ok=\(expected) with no timeout, got \(result)")
            }
            print("PASS: \(name)")
        }
        let incomplete = try await Task.detached { try request(command, path: url.path, endRequest: false) }.value
        guard !incomplete.ok, incomplete.errorCode == CommandResult.timeoutErrorCode else {
            throw Failure(message: "An unterminated request did not report a timeout")
        }
        guard executor.calls == 3 else { throw Failure(message: "Invalid requests reached CommandBridge") }
        print("PASS: Unterminated request reports a timeout without reaching CommandBridge")

        let replied = DispatchSemaphore(value: 0)
        let waiting = Task.detached {
            defer { replied.signal() }
            return try request(command + Data([10]), path: url.path, endRequest: true)
        }
        guard waitWhileMainActorIsBusy(replied) else {
            throw Failure(message: "A queued command kept its connection while the main actor was busy")
        }
        let expired = try await waiting.value
        guard !expired.ok, expired.errorCode == CommandResult.timeoutErrorCode,
              expired.message?.contains("didn't start") == true, executor.calls == 3 else {
            throw Failure(message: "An expired command was not rejected before execution")
        }
        print("PASS: Queued command expires while the main actor is busy")

        var mode = stat()
        guard lstat(url.path, &mode) == 0, mode.st_mode & 0o777 == 0o600 else {
            throw Failure(message: "Socket is not owner-only")
        }

        // Pre-existing group-writable directories (e.g., restored backups / umask 002) are tightened safely.
        let looseDir = URL(fileURLWithPath: "/tmp/tessera-socket-loose-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: looseDir, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o775])
        defer { try? FileManager.default.removeItem(at: looseDir) }
        chmod(looseDir.path, 0o775)
        let looseSocket = looseDir.appendingPathComponent("tessera.sock")
        let tightened = SocketServer(url: looseSocket)
        tightened.start()
        defer { tightened.stop() }
        var dirStat = stat()
        guard tightened.isListening, stat(looseDir.path, &dirStat) == 0, dirStat.st_mode & 0o022 == 0 else {
            throw Failure(message: "Group-writable socket directory was not tightened cleanly")
        }
        print("PASS: Group-writable socket directory is tightened automatically")
    }

    @MainActor private static func waitWhileMainActorIsBusy(_ replied: DispatchSemaphore) -> Bool {
        // Keep the fake executor's main actor from starting the queued command.
        replied.wait(timeout: .now() + .seconds(7)) == .success
    }

    nonisolated static func request(_ payload: Data, path: String, endRequest: Bool) throws -> CommandResult {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure(message: "socket failed") }
        defer { close(fd) }
        var noSigPipe: Int32 = 1
        // Let the server's five-second read deadline expire before the fixture client gives up.
        var timeout = timeval(tv_sec: 8, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw Failure(message: "Socket path too long") }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { throw Failure(message: "connect failed") }
        try payload.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress?.advanced(by: offset), raw.count - offset)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw Failure(message: "write failed") }
                offset += n
            }
        }
        if endRequest { shutdown(fd, SHUT_WR) }
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while response.count < 64 * 1024 {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { break }
            response.append(contentsOf: buffer.prefix(n))
            if response.contains(10) { break }
        }
        return try JSONDecoder().decode(CommandResult.self, from: response)
    }
}
