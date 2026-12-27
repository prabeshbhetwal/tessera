import Darwin
import Foundation
import TesseraCore

/// The socket file: who may own it, and how one copy of Tessera replaces another's without two of them serving it.
enum SocketEndpoint {
    /// Another copy of Tessera holds the directory lock or, if older, still answers on the socket. During a relaunch
    /// that copy is on its way out, so the same attempt can succeed a moment later.
    static func isContention(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == NSPOSIXErrorDomain && [Int(EWOULDBLOCK), Int(EADDRINUSE)].contains(error.code)
    }

    /// A listening socket and the directory lock that makes it the only one. The lock lasts as long as the server, so
    /// nobody has to guess whether it is alive: a busy one refuses connections exactly like a dead one.
    struct Claim {
        let listener: Int32
        fileprivate let lock: Int32
        fileprivate let path: String
        fileprivate let file: stat

        /// Removes the socket file if it is still ours, then lets another copy listen. `listener` belongs to its source.
        func release() {
            _ = unlinkOwnedSocket(at: path, matching: file)
            close(lock)
        }
    }

    static func listen(at url: URL) throws -> Claim {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lock = try lockDirectory(url.deletingLastPathComponent().path)
        do {
            let (listener, file) = try listenLocked(at: url.path)
            return Claim(listener: listener, lock: lock, path: url.path, file: file)
        } catch {
            close(lock)
            throw error
        }
    }

    /// Serialise endpoint changes between copies of Tessera. Require an owned directory with no group or other write bits.
    private static func lockDirectory(_ directory: String) throws -> Int32 {
        let fd = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw posixError("open socket directory") }
        var locked = false
        defer { if !locked { close(fd) } }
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
        locked = true
        return fd
    }

    private static func listenLocked(at path: String) throws -> (Int32, stat) {
        try clearStaleSocket(at: path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw posixError("socket") }
        var listening = false
        defer { if !listening { close(fd) } }
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            throw posixError("configure socket")
        }
        guard let bound = UnixSocket.withAddress(path, { bind(fd, $0, $1) }) else {
            throw posixError("socket path", ENAMETOOLONG)
        }
        guard bound == 0 else { throw posixError("bind") }
        var file = stat()
        guard lstat(path, &file) == 0 else { throw posixError("inspect bound socket") }
        guard isOwnedSocket(file) else { throw posixError("bound socket ownership", EACCES) }
        // Owner-only before anyone can connect (listen hasn't been called yet).
        guard fchmodat(AT_FDCWD, path, 0o600, AT_SYMLINK_NOFOLLOW) == 0, Darwin.listen(fd, SOMAXCONN) == 0 else {
            let error = posixError("chmod/listen")
            _ = unlinkOwnedSocket(at: path, matching: file)
            throw error
        }
        listening = true
        return (fd, file)
    }

    private static func clearStaleSocket(at path: String) throws {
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
        guard let connected = UnixSocket.withAddress(path, { connect(probe, $0, $1) }) else {
            throw posixError("socket path", ENAMETOOLONG)
        }
        guard connected == -1, errno == ECONNREFUSED, unlinkOwnedSocket(at: path, matching: file) else {
            throw posixError("existing socket may be in use", EADDRINUSE)
        }
    }

    private static func isOwnedSocket(_ file: stat) -> Bool {
        file.st_uid == geteuid() && file.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK)
    }

    fileprivate static func unlinkOwnedSocket(at path: String, matching original: stat) -> Bool {
        var current = stat()
        return lstat(path, &current) == 0 && isOwnedSocket(current)
            && current.st_dev == original.st_dev && current.st_ino == original.st_ino && unlink(path) == 0
    }

    private static func posixError(_ what: String, _ code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSLocalizedDescriptionKey: "\(what): \(String(cString: strerror(code)))"])
    }
}
