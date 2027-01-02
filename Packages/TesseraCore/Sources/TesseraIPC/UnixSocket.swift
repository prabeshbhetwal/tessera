import Darwin
import Foundation

/// Opening the local automation socket. Waits use a monotonic deadline, like `SocketLine`.
public enum UnixSocket {
    public enum ConnectResult: Equatable, Sendable {
        /// A nonblocking, close-on-exec descriptor the caller must close.
        case connected(Int32)
        /// No socket at the path, or nothing listening on it.
        case notListening
        case pathTooLong
        case timedOut
        /// The listener runs as another user.
        case foreignPeer
        case failed(Int32)
    }

    public static func connect(to path: String, until deadline: ContinuousClock.Instant) -> ConnectResult {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .failed(errno) }
        var keep = false
        defer { if !keep { close(fd) } }
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return .failed(errno) }
        guard let started = withAddress(path, { Darwin.connect(fd, $0, $1) == 0 ? 0 : errno }) else { return .pathTooLong }
        switch finishConnecting(fd, error: started, until: deadline) {
        case 0: break
        case ENOENT, ECONNREFUSED: return .notListening
        case ETIMEDOUT: return .timedOut
        case let error: return .failed(error)
        }
        guard peerIsCurrentUser(fd) else { return .foreignPeer }
        keep = true
        return .connected(fd)
    }

    /// Resolves a nonblocking `connect` that returned `error` (0 when it succeeded at once). The kernel finishes an
    /// EINPROGRESS or interrupted connect by itself; calling `connect` again would misreport it.
    static func finishConnecting(_ fd: Int32, error: Int32, until deadline: ContinuousClock.Instant) -> Int32 {
        guard [EINPROGRESS, EALREADY, EINTR].contains(error) else { return error == EISCONN ? 0 : error }
        switch SocketLine.wait(fd, for: Int16(POLLOUT), until: deadline) {
        case .ready: break
        case .timedOut: return ETIMEDOUT
        case .failed: return EIO
        }
        var outcome: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &outcome, &size) == 0 else { return errno }
        return outcome
    }

    public static func peerIsCurrentUser(_ fd: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == geteuid()
    }

    /// Maximum UTF-8 byte count that fits in `sockaddr_un.sun_path` excluding its NUL terminator.
    public static var maxPathLength: Int { MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1 }

    /// The user's own folder under `/var/folders`: short whatever the home folder is called, private to the user, and
    /// not emptied while Tessera runs as `/tmp` is.
    public static func darwinUserDirectory() -> URL? {
        var path = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_DIR, &path, path.count)
        guard length > 1, length <= path.count else { return nil }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }

    /// Standard automation socket path, falling back to `darwinUserDirectory` when the user's Application Support path
    /// exceeds `sockaddr_un.sun_path` (103 UTF-8 bytes on macOS).
    public static func defaultSocketURL(
        applicationSupport: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
        userDirectory: URL? = darwinUserDirectory()
    ) -> URL? {
        [applicationSupport, userDirectory].lazy.compactMap { $0 }.map {
            $0.appendingPathComponent("Tessera", isDirectory: true).appendingPathComponent("tessera.sock")
        }.first { $0.path.utf8.count <= maxPathLength }
    }

    /// Calls `body` with a `sockaddr_un` for `path`; nil if the path doesn't fit in `sun_path`.
    public static func withAddress<R>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> R) -> R? {
        var addr = sockaddr_un()
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, !bytes.contains(0), bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
}
