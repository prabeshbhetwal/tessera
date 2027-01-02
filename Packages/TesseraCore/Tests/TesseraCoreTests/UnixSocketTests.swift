import Darwin
import Foundation
import Testing
@testable import TesseraIPC

struct UnixSocketTests {
    /// A nonblocking connect to a loopback TCP port: unlike a local socket, it reliably reports EINPROGRESS.
    private func pendingConnection(listening: Bool) throws -> (client: Int32, listener: Int32?, error: Int32) {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, size) == 0 && getsockname(listener, $0, &size) == 0
            }
        }
        try #require(bound)
        // A closed port refuses; a bound one that never listens just stays silent.
        if listening { try #require(listen(listener, 1) == 0) } else { close(listener) }
        let client = socket(AF_INET, SOCK_STREAM, 0)
        try #require(fcntl(client, F_SETFL, O_NONBLOCK) == 0)
        let error = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, size) == 0 ? 0 : errno }
        }
        return (client, listening ? listener : nil, error)
    }

    @Test func pendingConnectWaitsForItsOutcome() throws {
        let accepted = try pendingConnection(listening: true)
        defer { close(accepted.client); accepted.listener.map { _ = close($0) } }
        #expect(accepted.error == EINPROGRESS)
        #expect(UnixSocket.finishConnecting(accepted.client, error: accepted.error, until: .now + .seconds(2)) == 0)

        let refused = try pendingConnection(listening: false)
        defer { close(refused.client) }
        #expect(UnixSocket.finishConnecting(refused.client, error: refused.error, until: .now + .seconds(2)) == ECONNREFUSED)
    }

    @Test func connectOutcomesAreNotRetriedOrInvented() throws {
        var pair: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { pair.forEach { close($0) } }
        #expect(UnixSocket.finishConnecting(pair[0], error: 0, until: .now) == 0)
        #expect(UnixSocket.finishConnecting(pair[0], error: EISCONN, until: .now) == 0)
        #expect(UnixSocket.finishConnecting(pair[0], error: EACCES, until: .now + .seconds(1)) == EACCES)
        #expect(UnixSocket.finishConnecting(pair[0], error: EINTR, until: .now + .seconds(1)) == 0)
        #expect(UnixSocket.finishConnecting(pair[0], error: EINPROGRESS, until: .now - .seconds(1)) == ETIMEDOUT)
    }

    @Test func localSocketStates() throws {
        let directory = "/tmp/tsr-\(UUID().uuidString.prefix(8))"
        try #require(mkdir(directory, 0o700) == 0)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = directory + "/s"
        #expect(UnixSocket.connect(to: path, until: .now + .seconds(1)) == .notListening)
        #expect(UnixSocket.connect(to: String(repeating: "x", count: 104), until: .now + .seconds(1)) == .pathTooLong)

        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(UnixSocket.withAddress(path, { bind(listener, $0, $1) }) == 0)
        try #require(listen(listener, 1) == 0)
        guard case let .connected(fd) = UnixSocket.connect(to: path, until: .now + .seconds(1)) else {
            Issue.record("could not connect")
            return
        }
        #expect(fcntl(fd, F_GETFD) & FD_CLOEXEC != 0)
        #expect(fcntl(fd, F_GETFL) & O_NONBLOCK != 0)
        close(fd)
        close(listener)
        #expect(UnixSocket.connect(to: path, until: .now + .seconds(1)) == .notListening)
    }

    @Test func defaultSocketURLFallsBackWhenApplicationSupportExceedsSunPath() {
        let short = URL(fileURLWithPath: "/Users/ada/Library/Application Support", isDirectory: true)
        let user = URL(fileURLWithPath: "/var/folders/zz/zyxvpxvq6csfxvn_n0000000000000/0", isDirectory: true)
        #expect(UnixSocket.defaultSocketURL(applicationSupport: short, userDirectory: user)?.path
                == "/Users/ada/Library/Application Support/Tessera/tessera.sock")

        let longUser = String(repeating: "a", count: 80)
        let long = URL(fileURLWithPath: "/Users/\(longUser)/Library/Application Support", isDirectory: true)
        let fallback = UnixSocket.defaultSocketURL(applicationSupport: long, userDirectory: user)
        #expect(fallback?.path == user.path + "/Tessera/tessera.sock")
        #expect((fallback?.path.utf8.count ?? .max) <= UnixSocket.maxPathLength)
        #expect(UnixSocket.defaultSocketURL(applicationSupport: nil, userDirectory: user) == fallback)
        #expect(UnixSocket.defaultSocketURL(applicationSupport: long, userDirectory: nil) == nil)
        #expect(UnixSocket.defaultSocketURL(applicationSupport: nil) != nil)
    }

    @Test func executablePathIsAbsoluteAndResolved() throws {
        let path = try #require(ExecutablePath.current())
        #expect(path.hasPrefix("/"))
        #expect(FileManager.default.isExecutableFile(atPath: path))
        let resolvedPath = try #require(realpath(path, nil))
        defer { free(resolvedPath) }
        let canonicalPath = String(cString: resolvedPath)
        #expect(canonicalPath == path)
    }
}
