import AppKit
import Darwin
import Foundation

extension SPI {
    private typealias Connection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CopyWindowSpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    /// Read-only optional Space identity. Tiling remains available when the OS does not expose this information.
    static func activeWorkspaceIDs(in topology: WindowTopology) -> [String: UInt64]? {
        guard let mainConnection = cgsMainConnectionID,
              let copySpaces = cgsCopyManagedDisplaySpaces else { return nil }
        let connection = mainConnection()
        guard let value = copySpaces(connection)?.takeRetainedValue(),
              let rows = value as? [[String: Any]] else { return nil }
        var byUUID: [String: UInt64] = [:]
        for row in rows {
            guard let uuid = row["Display Identifier"] as? String,
                  let current = row["Current Space"] as? [String: Any],
                  let number = (current["ManagedSpaceID"] ?? current["id64"]) as? NSNumber else { continue }
            guard byUUID.updateValue(number.uint64Value, forKey: uuid) == nil else { return nil }
        }
        return workspaceIDs(byUUID: byUUID, in: topology)
    }

    static func workspaceIDs(byUUID: [String: UInt64], in topology: WindowTopology) -> [String: UInt64]? {
        // When "Displays have separate Spaces" is off, SkyLight reports one shared Space under "Main".
        if byUUID.count == 1, let shared = byUUID["Main"], !topology.displays.isEmpty {
            var result: [String: UInt64] = [:]
            for display in topology.displays {
                guard result.updateValue(shared, forKey: display.key) == nil else { return nil }
            }
            return result
        }
        var result: [String: UInt64] = [:]
        var assigned = Set<String>()
        for display in topology.displays {
            guard let uuid = display.uuid, assigned.insert(uuid).inserted,
                  let space = byUUID[uuid], result[display.key] == nil else { return nil }
            result[display.key] = space
        }
        return result
    }

    /// Whether `window` is on any desktop, shown or not. Read-only; `nil` when the OS does not expose this information.
    static func isOnADesktop(_ window: CGWindowID) -> Bool? {
        let allSpaces: Int32 = 7
        guard let mainConnection = cgsMainConnectionID, let copySpaces = cgsCopySpacesForWindows,
              let spaces = copySpaces(mainConnection(), allSpaces, [window] as CFArray)?.takeRetainedValue() else { return nil }
        return CFArrayGetCount(spaces) > 0
    }

    nonisolated(unsafe) private static let workspaceSymbols = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let cgsMainConnectionID: Connection? = workspaceSymbols
        .flatMap { dlsym($0, "CGSMainConnectionID") }
        .map { unsafeBitCast($0, to: Connection.self) }
    private static let cgsCopyManagedDisplaySpaces: CopySpaces? = workspaceSymbols
        .flatMap { dlsym($0, "CGSCopyManagedDisplaySpaces") }
        .map { unsafeBitCast($0, to: CopySpaces.self) }
    private static let cgsCopySpacesForWindows: CopyWindowSpaces? = workspaceSymbols
        .flatMap { dlsym($0, "CGSCopySpacesForWindows") }
        .map { unsafeBitCast($0, to: CopyWindowSpaces.self) }
}
