import Darwin
import Foundation
import TesseraIPC

// `tessera` CLI (M2 spec §5): argv → Command JSON over the app's Unix socket → CommandResult.
// Exit codes: 0 ok, 1 command error, 2 usage error, 3 app unavailable, 4 timeout.

enum Exit: Int32 { case ok = 0, commandError = 1, usage = 2, notRunning = 3, timedOut = 4 }

/// How long to wait for the app's answer before giving up.
let readTimeoutSeconds = 60

let arguments = Array(CommandLine.arguments.dropFirst())
let optionPrefix = arguments.firstIndex(of: "--").map { Array(arguments[..<$0]) } ?? arguments
let wantsJSON = optionPrefix.contains("--json")

func fail(_ message: String, _ code: Exit) -> Never {
    let result: CommandResult = code == .timedOut ? .timeout(message) : .failure(message)
    if wantsJSON, let data = try? JSONEncoder().encode(result) {
        print(String(decoding: data, as: UTF8.self))
    } else {
        FileHandle.standardError.write(Data("tessera: \(message)\n".utf8))
    }
    exit(code.rawValue)
}

func appVersion() -> String? {
    guard let path = ExecutablePath.current() else { return nil }
    let infoURL = URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
    guard let plist = NSDictionary(contentsOf: infoURL) else { return nil }
    return plist["CFBundleShortVersionString"] as? String
}

if arguments.isEmpty {
    FileHandle.standardError.write(Data((CommandParser.usage + "\n").utf8))
    exit(Exit.usage.rawValue)
}
if ["-h", "--help", "help"].contains(arguments[0]) {
    print(CommandParser.usage)
    exit(Exit.ok.rawValue)
}
if ["-v", "--version", "version"].contains(arguments[0]) {
    print("tessera \(appVersion() ?? "(dev)")")
    exit(Exit.ok.rawValue)
}

var command: Command
do {
    command = try CommandParser.parse(arguments: arguments)
} catch {
    fail("\(error.localizedDescription)\n\(CommandParser.usage)", .usage)
}

// The app has a different working directory: resolve settings paths here.
func absolute(_ path: String) -> String {
    let expanded = (path as NSString).expandingTildeInPath
    return URL(fileURLWithPath: expanded, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
        .standardizedFileURL.path
}
switch command {
case .exportSettings(let path): command = .exportSettings(path: absolute(path))
case .importSettings(let path): command = .importSettings(path: absolute(path))
default: break
}

// MARK: Socket round trip

guard let socketPath = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
    .appendingPathComponent("Tessera/tessera.sock").path else {
    fail("no Application Support directory", .notRunning)
}

/// How long to wait for the app to accept the connection, and then to take the request.
let sendTimeoutSeconds = 5

func connectToApp(_ path: String) -> Int32 {
    switch UnixSocket.connect(to: path, until: .now + .seconds(sendTimeoutSeconds)) {
    case .connected(let fd): return fd
    case .notListening: fail("Tessera isn't running. Open Tessera.app and try again.", .notRunning)
    case .pathTooLong: fail("the automation socket path is too long", .commandError)
    case .timedOut:
        fail("Tessera didn't accept the connection within \(sendTimeoutSeconds) seconds. The command was not sent.", .timedOut)
    case .foreignPeer: fail("the automation socket belongs to a different account", .commandError)
    case .failed(let error): fail("couldn't connect to Tessera: \(String(cString: strerror(error)))", .commandError)
    }
}

guard var request = try? JSONEncoder().encode(command) else { fail("couldn't encode the command", .commandError) }
guard request.count <= SocketLine.requestLimit else { fail("the command is too large", .commandError) }
let fd = connectToApp(socketPath)
request.append(UInt8(ascii: "\n"))
let write = SocketLine.write(request, to: fd, until: .now + .seconds(sendTimeoutSeconds))
// A busy app answers and hangs up without reading the request, so a failed send can still have an answer waiting.
let response = SocketLine.read(from: fd, limit: SocketLine.responseLimit, until: .now + .seconds(write == .sent ? readTimeoutSeconds : 1))
close(fd)
let line: Data
switch response {
case .line(let data): line = data
default:
    switch write {
    case .timedOut: fail("Tessera didn't take the request within \(sendTimeoutSeconds) seconds.", .timedOut)
    case .failed: fail("lost the connection to Tessera while sending the command", .notRunning)
    case .sent: break
    }
    switch response {
    case .timedOut:
        fail("Tessera didn't answer within \(readTimeoutSeconds) seconds. The command may still have run. Check before running it again.",
             .timedOut)
    case .oversized: fail("Tessera's response was too large", .commandError)
    default: fail("no response from Tessera", .commandError)
    }
}
guard let result = try? JSONDecoder().decode(CommandResult.self, from: line) else {
    fail("no valid response from Tessera", .commandError)
}

// MARK: Output

func describe(_ r: CGRect) -> String {
    func whole(_ value: CGFloat) -> String {
        Int(exactly: value.rounded(.towardZero)).map(String.init) ?? "?"
    }
    return "\(whole(r.width))x\(whole(r.height)) at (\(whole(r.minX)), \(whole(r.minY)))"
}

if wantsJSON {
    print(String(decoding: line, as: UTF8.self))
} else if result.ok {
    for d in result.displays ?? [] {
        print("\(d.index)  \(d.name ?? "Display")  id:\(d.id)  \(describe(d.frame))  "
            + "\(d.columnCountDescription) (\(d.minColumns)–\(d.maxColumns))")
    }
    if let w = result.window {
        let app = [w.app, w.bundleID.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        print("\(app.isEmpty ? "Window" : app)  \(describe(w.frame))  display \(w.displayIndex.map(String.init) ?? "?")")
    }
    if let message = result.message { print(message) }
}
if !result.ok {
    let code: Exit = result.errorCode == CommandResult.timeoutErrorCode ? .timedOut : .commandError
    if !wantsJSON { fail(result.message ?? "command failed", code) }
    exit(code.rawValue)
}
exit(Exit.ok.rawValue)
