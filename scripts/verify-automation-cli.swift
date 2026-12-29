import Darwin
import Foundation
import TesseraCore

@MainActor private final class CLIExecutor: CommandExecuting {
    var received: [Command] = []
    func execute(_ command: Command, source: CommandSource) async -> CommandResult {
        received.append(command)
        switch command {
        case .describeWindow: return .failure("No window to move")
        case .tileWindows: return CommandResult(ok: false, message: "Tile undone", superseded: true)
        case .undo:
            try? await Task.sleep(for: .seconds(3))
            return .success
        case .redo: return .failure("Nothing to redo")
        case .listDisplays:
            return CommandResult(ok: true, displays: [DisplayInfo(index: 1, id: "fixture", name: "Fixture", frame: CGRect(x: 0, y: 0, width: 1200, height: 800),
                                                                 columns: 4, minColumns: 2, maxColumns: 6)])
        default: return .success
        }
    }
}

/// Runs real `tessera` binaries against the production server. The home folder is a fixture, so a running Tessera's
/// socket is never touched.
extension VerifyAutomation {
    @MainActor static func verifyCLI(_ binaries: ArraySlice<String>) async throws {
        // /private/tmp: a process sees its working directory with symlinks resolved.
        let home = URL(fileURLWithPath: "/private/tmp/tsr-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: home); CommandBridge.executor = nil }
        let url = home.appendingPathComponent("Library/Application Support/Tessera/tessera.sock")
        let executor = CLIExecutor()
        CommandBridge.executor = executor
        for (index, binary) in binaries.enumerated() {
            let name = index == 0 ? "this CLI" : "previous CLI"
            func expect(_ status: Int32, _ arguments: [String], _ text: String, also detail: String = "") async throws {
                let (code, output) = try await Task.detached { try run(binary, arguments, home: home) }.value
                guard code == status, text.isEmpty || output.contains(text), detail.isEmpty || output.contains(detail) else {
                    let summary = arguments.map { String($0.prefix(80)) }
                    throw Failure(message: "\(name) \(summary): expected exit \(status) with '\(text)' '\(detail)', got \(code): \(output)")
                }
            }
            try await expect(3, ["displays"], "isn't running")
            try await expect(2, ["not-a-command"], "unknown command")
            let server = SocketServer(url: url, limits: .init(execution: .milliseconds(200)))
            server.start()
            try await expect(0, ["displays"], "Fixture  id:fixture  1200x800 at (0, 0)  4 columns (2–6)")
            try await expect(0, ["displays", "--json"], "\"ok\":true")
            try await expect(1, ["window"], "No window to move")
            try await expect(1, ["window", "--json"], "\"ok\":false")
            // A newer command taking over is an error of its own, never a timeout.
            try await expect(1, ["tile"], "Tile undone")
            if index == 0 {
                try await expect(1, ["tile", "--json"], "\"superseded\":true")
                try await expect(4, ["undo"], "stopped the command")
                try await expect(4, ["undo", "--json"], "\"errorCode\":\"timeout\"")
                try await expect(1, ["redo"], "Nothing to redo")
            }
            executor.received = []
            try await expect(0, ["apply", "--cols", "2-4", "--band", "top", "--display", "id:fixture"], "")
            try await expect(0, ["settings", "export", "relative.json"], "")
            guard executor.received == [.apply(.span(columns: 2...4, band: .top), display: .id("fixture")),
                                        .exportSettings(path: home.path + "/relative.json")] else {
                throw Failure(message: "\(name) sent different commands: \(executor.received)")
            }
            server.stop()
            try await expect(3, ["displays"], "isn't running")
            if index == 0 {
                let expired = SocketServer(url: url, limits: .init(start: .zero))
                expired.start()
                try await expect(4, ["displays"], "didn't start the command")
                expired.stop()

                CommandBridge.executor = nil
                let starting = SocketServer(url: url)
                starting.start()
                try await expect(4, ["displays", "--json"], "still starting up", also: "\"errorCode\":\"timeout\"")
                starting.stop()
                CommandBridge.executor = executor

                // The listener never reads. This request exceeds the Unix socket's send buffer.
                let stalled = try SocketEndpoint.listen(at: url)
                defer { stalled.release(); close(stalled.listener) }
                let name = String(repeating: "a", count: 60_000)
                try await expect(4, ["cycle", name, "--json"], "didn't take the request", also: "\"errorCode\":\"timeout\"")
                print("PASS: CLI reports cold-start and send timeouts as exit 4 with a JSON error code")
            }
            let full = SocketServer(url: url, limits: .init(connections: 0))
            full.start()
            var answered = 0
            for _ in 0..<40 {
                let (code, output) = try await Task.detached { try run(binary, ["displays"], home: home) }.value
                if code == 1, output.contains("busy") { answered += 1 }
            }
            full.stop()
            // An earlier CLI gives up when the refusal arrives before it has sent its request, and always did.
            guard answered == 40 || index > 0 else { throw Failure(message: "\(name) understood \(answered) of 40 busy answers") }
            print("PASS: \(name): exit codes, output, command framing and \(answered)/40 busy answers")
        }
    }

    nonisolated private static func run(_ binary: String, _ arguments: [String], home: URL) throws -> (Int32, String) {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        process.currentDirectoryURL = home
        process.environment = ["CFFIXED_USER_HOME": home.path, "HOME": home.path]
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
