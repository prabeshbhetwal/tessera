import Darwin
import MachO

public enum ExecutablePath {
    /// The running binary with symlinks resolved. argv[0] is only what the caller typed: a bare name when the shell
    /// found the command on PATH, or anything at all from another launcher.
    public static func current() -> String? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0, let resolved = realpath(buffer, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
