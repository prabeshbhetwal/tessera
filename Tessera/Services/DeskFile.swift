import Foundation

/// The file behind Restore My Desk. It says which apps were open and where, so only this account may read it. Every read
/// and write happens off the main thread, in the order asked for.
@MainActor
final class DeskFile {
    nonisolated let url: URL
    private let queue: DispatchQueue

    init(_ url: URL, queue: DispatchQueue = DispatchQueue(label: "com.prabeshbhetwal.Tessera.desks", qos: .utility)) {
        (self.url, self.queue) = (url, queue)
    }

    /// Its contents, and whether there is a file at all: one that can't be read can still be deleted.
    func load() async -> (data: Data?, exists: Bool) {
        await run { url in
            guard Self.exists(url) else { return (nil, false) }
            // Tighten a file that something else has opened up, before reading it.
            if let mode = try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, mode & 0o077 != 0 {
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
            return (try? Data(contentsOf: url), true)
        }
    }

    func save(_ data: Data) async throws {
        try await run { url in
            Result {
                let folder = url.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                // Created for this account alone, then moved into place, so nobody can read it at any moment.
                let draft = folder.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
                let file = open(draft.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
                guard file >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                do {
                    let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
                    try handle.write(contentsOf: data)
                    try handle.close()
                    guard rename(draft.path, url.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                } catch {
                    unlink(draft.path)
                    throw error
                }
            }
        }.get()
    }

    /// Returns only once the disk says the file is gone.
    func remove() async throws {
        try await run { url in
            Result {
                guard unlink(url.path) == 0 || errno == ENOENT else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                guard !Self.exists(url) else { throw POSIXError(.EIO) }
            }
        }.get()
    }

    /// Queued before the first suspension, so calls keep their order.
    private func run<Value: Sendable>(_ work: @escaping @Sendable (URL) -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            queue.async { [url] in continuation.resume(returning: work(url)) }
        }
    }

    nonisolated private static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }
}
