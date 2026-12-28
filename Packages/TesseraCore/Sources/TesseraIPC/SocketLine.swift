import Darwin
import Foundation

/// One line of the local automation protocol. All I/O has a monotonic deadline.
public enum SocketLine {
    public static let requestLimit = 64 * 1024
    public static let responseLimit = 256 * 1024

    public enum ReadResult {
        case line(Data)
        case timedOut
        case incomplete
        case oversized
    }

    public static func read(from fd: Int32, limit: Int, until deadline: ContinuousClock.Instant) -> ReadResult {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while ContinuousClock.now < deadline {
            let n = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, MSG_DONTWAIT) }
            if n < 0 {
                if errno == EINTR { continue }
                guard wouldBlock else { return .incomplete }
                switch wait(fd, for: Int16(POLLIN), until: deadline) {
                case .ready: continue
                case .timedOut: return .timedOut
                case .failed: return .incomplete
                }
            }
            if n == 0 { return data.isEmpty ? .incomplete : .line(data) }
            let chunk = buffer.prefix(n)
            let end = chunk.firstIndex(of: UInt8(ascii: "\n"))
            let line = chunk.prefix(upTo: end ?? chunk.endIndex)
            guard line.count <= limit - data.count else { return .oversized }
            data.append(contentsOf: line)
            if end != nil { return .line(data) }
        }
        return .timedOut
    }

    public enum WriteResult { case sent, timedOut, failed }

    /// Sends pre-framed bytes. Suppress SIGPIPE even if the peer disconnected before we admitted it.
    public static func write(_ data: Data, to fd: Int32, until deadline: ContinuousClock.Instant) -> WriteResult {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                guard ContinuousClock.now < deadline else { return .timedOut }
                let n = send(fd, raw.baseAddress?.advanced(by: offset), raw.count - offset, MSG_DONTWAIT | MSG_NOSIGNAL)
                if n < 0 {
                    if errno == EINTR { continue }
                    guard wouldBlock else { return .failed }
                    switch wait(fd, for: Int16(POLLOUT), until: deadline) {
                    case .ready: continue
                    case .timedOut: return .timedOut
                    case .failed: return .failed
                    }
                }
                guard n > 0 else { return .failed }
                offset += n
            }
            return .sent
        }
    }

    enum WaitResult { case ready, timedOut, failed }
    private static var wouldBlock: Bool { errno == EAGAIN || errno == EWOULDBLOCK }

    static func wait(_ fd: Int32, for events: Int16, until deadline: ContinuousClock.Instant) -> WaitResult {
        var descriptor = pollfd(fd: fd, events: events, revents: 0)
        while true {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { return .timedOut }
            let parts = remaining.components
            let seconds = min(parts.seconds, Int64(Int32.max / 1_000))
            let millis = min(Int64(Int32.max), seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000 + 1)
            let result = poll(&descriptor, 1, Int32(millis))
            if result > 0 { return .ready }
            if result < 0, errno != EINTR { return .failed }
        }
    }
}
