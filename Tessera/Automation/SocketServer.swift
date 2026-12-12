import Darwin
import Foundation
import os
import TesseraCore

/// Unix-domain socket the `tessera` CLI talks to (M2 spec §5).
/// Protocol: one request line (`Command` JSON) → one response line (`CommandResult` JSON), then close.
@MainActor
final class SocketServer {
    static var defaultURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Tessera", isDirectory: true)
            .appendingPathComponent("tessera.sock")
    }

    private let url: URL?
    private var source: (any DispatchSourceRead)?
    private var boundFile: stat?
    private(set) var isListening = false
    static private(set) var lastFailureMessage: String?
    private static let log = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "socket")
    private nonisolated static let acceptQueue = DispatchQueue(label: "com.prabeshbhetwal.Tessera.socket")
    private nonisolated static let connectionQueue = DispatchQueue(
        label: "com.prabeshbhetwal.Tessera.socket.connection", qos: .userInitiated, attributes: .concurrent)
    private nonisolated static let maxConnections = 8
    private nonisolated static let executionTimeoutSeconds = 45
    private let inFlight = OSAllocatedUnfairLock(initialState: 0)

    init(url: URL? = SocketServer.defaultURL) {
        self.url = url
    }

    func start() {
        guard source == nil else { return }
        guard let url else {
            Self.log.fault("no Application Support directory; CLI socket disabled")
            Self.lastFailureMessage = "Tessera couldn’t open its Application Support folder, so the command-line tool is unavailable."
            return
        }
        do {
            let (fd, file) = try Self.listen(at: url)
            boundFile = file
            source = Self.makeAcceptSource(fd, inFlight: inFlight)
            isListening = true
            Self.lastFailureMessage = nil
        } catch {
            isListening = false
            Self.lastFailureMessage = "The command-line tool couldn’t connect to Tessera’s settings folder. Check folder permissions and reopen Tessera."
            Self.log.error("CLI socket failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    func stop() {
        // Only the instance that is listening owns the socket file; a second launch quitting must not remove it.
        guard let source else { return }
        source.cancel()
        self.source = nil
        isListening = false
        if let url, let boundFile {
            try? Self.withSocketDirectory(url) { _ = Self.unlinkOwnedSocket(at: url.path, matching: boundFile) }
        }
        boundFile = nil
    }

    // MARK: - Listening

    private nonisolated static func listen(at url: URL) throws -> (Int32, stat) {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return try withSocketDirectory(url) {
            try listenLocked(at: url.path)
        }
    }

    /// Serialise endpoint changes between copies of Tessera. Require an owned directory with no group or other write bits.
    private nonisolated static func withSocketDirectory<T>(_ url: URL, _ action: () throws -> T) throws -> T {
        let directory = url.deletingLastPathComponent().path
        let fd = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw posixError("open socket directory") }
        defer { close(fd) }
        var file = stat()
        guard fstat(fd, &file) == 0 else { throw posixError("inspect socket directory") }
        guard file.st_uid == geteuid() else {
            throw posixError("socket directory owner", EACCES)
        }
        // A pre-existing directory restored from backup or created under umask 002 may have group/other write bits.
        // Tighten the already-opened O_NOFOLLOW descriptor instead of silently disabling the CLI forever.
        if file.st_mode & 0o022 != 0 {
            let tightened = (file.st_mode & 0o7777) & ~mode_t(0o022)
            guard fchmod(fd, tightened) == 0, fstat(fd, &file) == 0, file.st_mode & 0o022 == 0 else {
                throw posixError("socket directory permissions", EACCES)
            }
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw posixError("lock socket directory") }
        return try action()
    }

    private nonisolated static func listenLocked(at path: String) throws -> (Int32, stat) {
        try clearStaleSocket(at: path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw posixError("socket") }
        var listening = false
        defer { if !listening { close(fd) } }
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            throw posixError("configure socket")
        }
        guard let bound = withUnixAddress(path, { bind(fd, $0, $1) }) else {
            throw posixError("socket path", ENAMETOOLONG)
        }
        guard bound == 0 else { throw posixError("bind") }
        var file = stat()
        guard lstat(path, &file) == 0 else { throw posixError("inspect bound socket") }
        guard isOwnedSocket(file) else { throw posixError("bound socket ownership", EACCES) }
        // Owner-only before anyone can connect (listen hasn't been called yet).
        guard fchmodat(AT_FDCWD, path, 0o600, AT_SYMLINK_NOFOLLOW) == 0, Darwin.listen(fd, 16) == 0 else {
            let error = posixError("chmod/listen")
            _ = unlinkOwnedSocket(at: path, matching: file)
            throw error
        }
        listening = true
        return (fd, file)
    }

    private nonisolated static func clearStaleSocket(at path: String) throws {
        var file = stat()
        guard lstat(path, &file) == 0 else {
            if errno == ENOENT { return }
            throw posixError("inspect existing socket path")
        }
        guard isOwnedSocket(file) else { throw posixError("existing socket path is occupied", EEXIST) }
        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        guard probe >= 0 else { throw posixError("open socket probe") }
        defer { close(probe) }
        guard fcntl(probe, F_SETFL, O_NONBLOCK) == 0 else { throw posixError("configure socket probe") }
        guard let connected = withUnixAddress(path, { connect(probe, $0, $1) }) else {
            throw posixError("socket path", ENAMETOOLONG)
        }
        guard connected == -1, errno == ECONNREFUSED, unlinkOwnedSocket(at: path, matching: file) else {
            throw posixError("existing socket may be in use", EADDRINUSE)
        }
    }

    private nonisolated static func isOwnedSocket(_ file: stat) -> Bool {
        file.st_uid == geteuid() && file.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK)
    }

    private nonisolated static func unlinkOwnedSocket(at path: String, matching original: stat) -> Bool {
        var current = stat()
        return lstat(path, &current) == 0 && isOwnedSocket(current)
            && current.st_dev == original.st_dev && current.st_ino == original.st_ino && unlink(path) == 0
    }

    /// Nonisolated on purpose: handlers formed in a @MainActor method inherit main-actor
    /// isolation and trap when Dispatch runs them on `acceptQueue`.
    private nonisolated static func makeAcceptSource(_ fd: Int32, inFlight: OSAllocatedUnfairLock<Int>) -> any DispatchSourceRead {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { acceptPending(on: fd, inFlight: inFlight) }
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    private nonisolated static func acceptPending(on listener: Int32, inFlight: OSAllocatedUnfairLock<Int>) {
        // Yield the accept queue between batches so a sustained stream also lets cancellation run.
        for _ in 0..<16 {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return } // EAGAIN: drained
            guard fcntl(client, F_SETFD, FD_CLOEXEC) == 0, peerIsCurrentUser(client) else {
                close(client)
                continue
            }
            let admitted = inFlight.withLock { count in
                guard count < maxConnections else { return false }
                count += 1
                return true
            }
            guard admitted else {
                connectionQueue.async {
                    writeResult(.failure("Tessera is busy. Try again."), to: client, until: .now + .milliseconds(100))
                    close(client)
                }
                continue
            }
            let deadline = ContinuousClock.now + .seconds(5)
            connectionQueue.async { handle(client, inFlight: inFlight, deadline: deadline) }
        }
    }

    // MARK: - One connection

    private nonisolated static func handle(_ fd: Int32, inFlight: OSAllocatedUnfairLock<Int>,
                                           deadline: ContinuousClock.Instant) {
        guard case let .line(line) = SocketLine.read(from: fd, limit: SocketLine.requestLimit, until: deadline) else {
            reply(.failure("Empty, incomplete or oversized request."), to: fd, inFlight: inFlight)
            return
        }
        guard let command = try? JSONDecoder().decode(Command.self, from: line) else {
            reply(.failure("Invalid request: not a Tessera command."), to: fd, inFlight: inFlight)
            return
        }
        let startDeadline = ContinuousClock.now + .seconds(5)
        let notStarted = OSAllocatedUnfairLock(initialState: true)
        let replyPending = OSAllocatedUnfairLock(initialState: true)
        let expired = CommandResult.failure("Tessera was busy and didn't start the command. Try again.")
        let timedOut = CommandResult.failure("Tessera took too long to finish the command. Try again.")
        let finish: @Sendable (CommandResult) -> Void = { result in
            guard claim(replyPending) else { return }
            connectionQueue.async { reply(result, to: fd, inFlight: inFlight) }
        }
        let expiry = Task.detached {
            do { try await Task.sleep(until: startDeadline, clock: .continuous) }
            catch { return }
            guard claim(notStarted) else { return }
            finish(expired)
        }
        Task { @MainActor in
            guard claim(notStarted) else { return }
            expiry.cancel()
            guard ContinuousClock.now < startDeadline else { finish(expired); return }
            let executionDeadline = ContinuousClock.now + .seconds(executionTimeoutSeconds)
            let executionWatchdog = Task.detached {
                do { try await Task.sleep(until: executionDeadline, clock: .continuous) }
                catch { return }
                finish(timedOut)
            }
            let result = await CommandBridge.execute(command)
            executionWatchdog.cancel()
            finish(result)
        }
    }

    /// The deadline task and the executor contend for ownership of this connection.
    private nonisolated static func claim(_ available: OSAllocatedUnfairLock<Bool>) -> Bool {
        available.withLock { value in
            defer { value = false }
            return value
        }
    }

    private nonisolated static func peerIsCurrentUser(_ fd: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == geteuid()
    }

    private nonisolated static func reply(_ result: CommandResult, to fd: Int32, inFlight: OSAllocatedUnfairLock<Int>) {
        defer {
            close(fd)
            inFlight.withLock { $0 -= 1 }
        }
        writeResult(result, to: fd, until: .now + .seconds(5))
    }

    private nonisolated static func writeResult(_ result: CommandResult, to fd: Int32, until deadline: ContinuousClock.Instant) {
        guard var data = try? JSONEncoder().encode(result) else { return }
        if data.count > SocketLine.responseLimit {
            guard let failure = try? JSONEncoder().encode(CommandResult.failure("Tessera's response was too large.")) else { return }
            data = failure
        }
        data.append(UInt8(ascii: "\n"))
        _ = SocketLine.write(data, to: fd, until: deadline)
    }

    private nonisolated static func posixError(_ what: String, _ code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSLocalizedDescriptionKey: "\(what): \(String(cString: strerror(code)))"])
    }
}

/// Calls `body` with a `sockaddr_un` for `path`; nil if the path doesn't fit in `sun_path`.
private func withUnixAddress<R>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> R) -> R? {
    var addr = sockaddr_un()
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
    addr.sun_family = sa_family_t(AF_UNIX)
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
    return withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
}
