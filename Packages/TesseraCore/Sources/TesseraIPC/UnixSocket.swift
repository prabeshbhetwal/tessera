import Darwin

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

    /// Calls `body` with a `sockaddr_un` for `path`; nil if the path doesn't fit in `sun_path`.
    public static func withAddress<R>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> R) -> R? {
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
}
