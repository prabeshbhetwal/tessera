import Darwin
import Foundation
import TesseraCore

// `tessera` CLI (M2 spec §5): argv → Command JSON over the app's Unix socket → CommandResult.
// Exit codes: 0 ok, 1 command error, 2 usage error, 3 app not running, 4 no answer in time.

enum Exit: Int32 { case ok = 0, commandError = 1, usage = 2, notRunning = 3, timedOut = 4 }

/// How long to wait for the app's answer before giving up.
let readTimeoutSeconds = 60

let arguments = Array(CommandLine.arguments.dropFirst())
let optionPrefix = arguments.firstIndex(of: "--").map { Array(arguments[..<$0]) } ?? arguments
let wantsJSON = optionPrefix.contains("--json")

func fail(_ message: String, _ code: Exit) -> Never {
    if wantsJSON, let data = try? JSONEncoder().encode(CommandResult.failure(message)) {
        print(String(decoding: data, as: UTF8.self))
    } else {
        FileHandle.standardError.write(Data("tessera: \(message)\n".utf8))
    }
    exit(code.rawValue)
}

func appVersion() -> String? {
    let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let infoURL = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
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

func connectToApp(_ path: String) -> Int32? {
    var addr = sockaddr_un()
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
        fail("the automation socket path is too long", .commandError)
    }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { fail("couldn't create an automation socket", .commandError) }
    guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
        close(fd)
        fail("couldn't configure the automation socket", .commandError)
    }
    addr.sun_family = sa_family_t(AF_UNIX)
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
    let connected = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else {
        let error = errno
        close(fd)
        if error == ENOENT || error == ECONNREFUSED { return nil }
        fail("couldn't connect to Tessera: \(String(cString: strerror(error)))", .commandError)
    }
    var uid: uid_t = 0
    var gid: gid_t = 0
    guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else {
        close(fd)
        fail("the automation socket belongs to a different account", .commandError)
    }
    return fd
}

guard var request = try? JSONEncoder().encode(command) else { fail("couldn't encode the command", .commandError) }
guard request.count <= SocketLine.requestLimit else { fail("the command is too large", .commandError) }
guard let fd = connectToApp(socketPath) else { fail("Tessera isn't running. Open Tessera.app and try again.", .notRunning) }
request.append(UInt8(ascii: "\n"))
guard SocketLine.write(request, to: fd, until: .now + .seconds(5)) else {
    close(fd)
    fail("lost the connection to Tessera while sending the command", .notRunning)
}
let response = SocketLine.read(from: fd, limit: SocketLine.responseLimit, until: .now + .seconds(readTimeoutSeconds))
close(fd)
let line: Data
switch response {
case .line(let data): line = data
case .timedOut:
    fail("Tessera didn't answer within \(readTimeoutSeconds) seconds. The command may still have run. Check before running it again.",
         .timedOut)
case .incomplete: fail("no response from Tessera", .commandError)
case .oversized: fail("Tessera's response was too large", .commandError)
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
    if !wantsJSON { fail(result.message ?? "command failed", .commandError) }
    exit(Exit.commandError.rawValue)
}
exit(Exit.ok.rawValue)
