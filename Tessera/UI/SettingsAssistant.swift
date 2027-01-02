import Foundation
import OSLog
import TesseraCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Reads a search written as a sentence ("stop the windows touching each other") with Apple's on-device
/// model and names the settings it means. Runs only on Macs with Apple Intelligence on; nothing leaves the
/// Mac. Elsewhere it does nothing and the local `SettingsSearch` results stand alone.
enum SettingsAssistant {
    private static let log = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "settings-search")
    private static let byID = Dictionary(SettingsCatalog.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    private static let maxQueryLength = 160
    private static let responseTimeout: Duration = .seconds(5)

    /// True on macOS 26+, where the on-device FoundationModels framework ships.
    static var supportsOS: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return true }
        #endif
        return false
    }

    /// Asks the system over IPC: never call it on the main actor. Views read `AssistantAvailability` instead.
    private static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return SystemLanguageModel.default.isAvailable }
        #endif
        return false
    }

    /// Whether Apple Intelligence can answer now, read off the main actor.
    static func readAvailability() async -> Bool {
        await Task.detached(priority: .userInitiated) { isAvailable }.value
    }

    /// Worth asking when the search reads like a sentence, or when local matching found nothing.
    static func shouldAsk(_ query: String, localResults: Int) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace).count
        return words >= 3 || (localResults == 0 && query.count >= 4)
    }

    /// One session with its instructions already processed, for the next search of the panel that warmed it. A
    /// session keeps its transcript, so each search spends a fresh one: earlier searches never steer later picks.
    @MainActor private static var warm: (owner: ObjectIdentifier, session: AnyObject)?

    /// Loads the model and processes the instructions ahead of `owner`'s next search. Call only once the person has
    /// turned Apple Intelligence search on and it was found available; transfers an unused warm session to `owner`
    /// so a closing panel's `discardPrewarmed` never drops a reopening panel's session.
    @MainActor static func prewarm(owner: AnyObject) {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let id = ObjectIdentifier(owner)
            if let existing = warm {
                if existing.owner != id { warm = (id, existing.session) }
                return
            }
            let session = LanguageModelSession(instructions: instructions)
            session.prewarm(promptPrefix: Prompt { "Search: " })
            warm = (id, session)
        }
        #endif
    }

    /// Frees `owner`'s waiting session, for when its search closes or the switch is turned off. A panel closing as
    /// a new one opens leaves the new one's session alone.
    @MainActor static func discardPrewarmed(owner: AnyObject) {
        if warm?.owner == ObjectIdentifier(owner) { warm = nil }
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    @MainActor private static func takeSession(owner: AnyObject) -> LanguageModelSession {
        defer { discardPrewarmed(owner: owner) }
        let mine = warm?.owner == ObjectIdentifier(owner) ? warm?.session as? LanguageModelSession : nil
        return mine ?? LanguageModelSession(instructions: instructions)
    }
    #endif

    /// Up to three catalog entries, best first; empty when the model is unsure. Nil when it is unavailable, times
    /// out, is cancelled or fails, so the caller doesn't warm another session straight away.
    @MainActor static func suggest(for query: String, owner: AnyObject) async -> [SettingsEntry]? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let bounded = String(query.prefix(maxQueryLength))
            let session = takeSession(owner: owner)
            // Each child answers nil for failure; the timer always does. After 5 s the timer cancels the request,
            // but the group still waits for it to end: this bounds the answer only as far as `respond` honours
            // cancellation, not as a hard service timeout. A newer search or closing the panel stops showing it at
            // once, because `AssistantSearch` drops any answer that is no longer current.
            return await withTaskGroup(of: [SettingsEntry]?.self) { group in
                group.addTask {
                    do {
                        let reply = try await session.respond(to: "Search: \(bounded)", generating: SettingPicks.self)
                        // The model can only point at real settings: anything not in the catalog is dropped.
                        var seen: Set<String> = []
                        return Array(reply.content.ids.compactMap { id in seen.insert(id).inserted ? byID[id] : nil }.prefix(3))
                    } catch is CancellationError {
                        return nil
                    } catch {
                        log.error("On-device settings search failed: \(error.localizedDescription, privacy: .private)")
                        return nil
                    }
                }
                group.addTask {
                    try? await Task.sleep(for: responseTimeout)
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
        }
        #endif
        return nil
    }

    private static let instructions: String = {
        // Short lines keep the list well inside the model's context: the id already names the pane.
        let lines = SettingsCatalog.entries.map { e in e.id.hasSuffix("/\(e.title)") ? e.id : "\(e.id) | \(e.title)" }
        return """
        You help people find a setting in Tessera, a macOS window tiling app. Windows snap into columns on each \
        display; a ring appears while the trigger keys are held. Read the search, work out which setting the \
        person wants to change, and answer with the ids of the best matches from this list, best first, at most \
        three. Use only ids from the list, copied exactly. If nothing fits, answer with no ids.

        \(lines.joined(separator: "\n"))
        """
    }()
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable
struct SettingPicks {
    @Guide(description: "Ids of the matching settings, best first, at most three, copied exactly from the list")
    var ids: [String]
}
#endif
