import Foundation

/// One searchable setting: where it lives and the words people might use for it.
public struct SettingsEntry: Sendable, Hashable, Identifiable {
    /// Settings pane key, the app's `SettingsPane` case name (`"displays"`).
    public let pane: String
    /// Section heading the setting sits under, shown in the result's breadcrumb.
    public let section: String
    /// The row's label as the user sees it.
    public let title: String
    /// Other words for it: what someone looking for this setting might type.
    public let keywords: [String]
    /// The literal the app tags the row with to scroll to and highlight it; nil only opens the pane.
    public let anchor: String?

    public init(_ pane: String, _ section: String, _ title: String, anchor: String? = "", _ keywords: [String] = []) {
        self.pane = pane
        self.section = section
        self.title = title
        self.keywords = keywords
        self.anchor = anchor == "" ? title : anchor
    }

    public var id: String { "\(pane)/\(anchor ?? title)" }
}

/// Forgiving local search over `SettingsCatalog`: ignores filler words ("how do I remove the…"), treats
/// synonyms as the same word (spacing, gap, gutter), tolerates typos, and matches words still being typed.
public enum SettingsSearch {
    /// Best matches first; empty for an empty query or when nothing is close enough.
    public static func results(for query: String, limit: Int = 12) -> [SettingsEntry] {
        results(for: query, limit: limit, in: index, vocabulary: vocabulary)
    }

    /// As `results(for:limit:)`, over other entries: tests check matching without the catalogue's titles.
    static func results(for query: String, limit: Int = 12, in entries: [SettingsEntry]) -> [SettingsEntry] {
        let index = entries.map(Indexed.init)
        return results(for: query, limit: limit, in: index, vocabulary: vocabulary(of: index))
    }

    private static func results(for query: String, limit: Int, in index: [Indexed],
                                vocabulary: Set<String>) -> [SettingsEntry] {
        let words = tokens(query)
        guard !words.isEmpty else { return [] }
        let meaningful = words.filter { !stopwords.contains($0) }
        let terms = (meaningful.isEmpty ? words : meaningful).map { Word($0, isKnown: vocabulary.contains($0)) }
        let phrase = normalise(query)
        let typed = " \(words.joined(separator: " ")) "
        let wanted = " \(terms.map(\.text).joined(separator: " ")) "
        return index.enumerated()
            .compactMap { position, item -> (Double, Int, SettingsEntry)? in
                let s = score(terms, phrase: phrase, typed: typed, wanted: wanted, item: item)
                return s >= threshold(terms.count) ? (s, position, item.entry) : nil
            }
            .sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
            .prefix(limit)
            .map(\.2)
    }

    /// A word with its synonym head and characters worked out once.
    struct Word: Sendable {
        let text: String
        let characters: [Character]
        let canonical: String
        let canonicalCharacters: [Character]
        /// A word from the synonym list or the settings themselves, so it is spelt as intended rather than mistyped.
        let isKnown: Bool

        init(_ text: String, isKnown: Bool = false) {
            self.text = text
            characters = Array(text)
            canonical = SettingsSearch.canonical(text)
            canonicalCharacters = Array(canonical)
            self.isKnown = isKnown || SettingsSearch.synonymIndex[text] != nil
        }
    }

    /// An entry with its words worked out once, so each keystroke only compares.
    private struct Indexed: Sendable {
        let entry: SettingsEntry
        let normalisedTitle: String
        let keywordPhrases: [String]
        /// The title's words come first.
        let fields: [(words: [Word], weight: Double)]

        init(_ entry: SettingsEntry) {
            self.entry = entry
            normalisedTitle = SettingsSearch.normalise(entry.title)
            let keywords = entry.keywords.map(SettingsSearch.tokens)
            keywordPhrases = keywords.map { " \($0.joined(separator: " ")) " }
            fields = [
                (SettingsSearch.tokens(entry.title).map { Word($0) }, 1),
                (keywords.flatMap { $0 }.map { Word($0) }, 0.95),
                (SettingsSearch.tokens(entry.section).map { Word($0) }, 0.7),
                (SettingsSearch.tokens(entry.pane.splitCamelCase).map { Word($0) }, 0.6),
            ]
        }
    }

    private static let index = SettingsCatalog.entries.map(Indexed.init)
    private static let vocabulary = vocabulary(of: index)

    /// Every word the entries use: typing one of these exactly is never a typo of another ("sound", "round").
    private static func vocabulary(of index: [Indexed]) -> Set<String> {
        Set(index.flatMap { $0.fields.flatMap { $0.words.map(\.text) } })
    }

    /// One word needs a strong match; longer queries can carry a word that matches nothing.
    private static func threshold(_ count: Int) -> Double { count == 1 ? 0.7 : 0.5 }

    private static func score(_ terms: [Word], phrase: String, typed: String, wanted: String, item: Indexed) -> Double {
        let titleCount = item.fields[0].words.count
        var covered = [Bool](repeating: false, count: titleCount)
        var total = 0.0, inTitle = 0
        for term in terms {
            var best = 0.0, hitTitle = false
            for (f, field) in item.fields.enumerated() {
                for (k, word) in field.words.enumerated() {
                    let m = match(term, word)
                    best = max(best, m * field.weight)
                    if f == 0, m >= 0.8 { covered[k] = true; hitTitle = true }
                }
            }
            total += best
            if hitTitle { inTitle += 1 }
        }
        let titleCovered = covered.filter { $0 }.count
        var result = total / Double(terms.count) + 0.1 * Double(inTitle) / Double(terms.count)
            + 0.05 * Double(titleCovered) / Double(max(titleCount, 1))
        // The words typed, in order, inside the title or one of the keyword phrases. Filler counts here, so a phrase
        // can tell "hide the ring" from "ring".
        if phrase.count >= 3, item.normalisedTitle.contains(phrase) { result += 0.3 }
        else if item.keywordPhrases.contains(where: {
            (terms.count >= 2 && $0.contains(wanted)) || (typed != wanted && $0.contains(typed))
        }) {
            result += 0.2
        }
        return result
    }

    /// How well a typed word matches a word of the entry, 0…1.
    static func match(_ typed: String, _ word: String) -> Double { match(Word(typed), Word(word)) }

    static func match(_ typed: Word, _ word: Word) -> Double {
        if typed.text == word.text { return 1 }
        if typed.canonical == word.canonical { return 0.92 }
        let n = typed.characters.count, m = word.characters.count
        // Still typing: "pad" for padding. Two letters only count as the start of a word.
        if n >= 2, word.text.hasPrefix(typed.text) { return n >= 3 ? 0.85 : 0.7 }
        if m >= 4, typed.text.hasPrefix(word.text) { return 0.8 }
        // A correctly spelt word is never a typo of another ("guide" and "glide", "help" and "top").
        if typed.isKnown { return 0 }
        let allowed = n >= 8 ? 2 : n >= 4 ? 1 : 0
        if allowed > 0 {
            // `distance` rejects lengths further apart than `allowed` itself, so each check gates on its own word.
            if distance(typed.characters, word.characters, limit: allowed) <= allowed { return 0.75 }
            // A typo of a group's head ("appearnce") matches its other words ("theme"), whatever their length.
            if word.canonical != word.text,
               distance(typed.characters, word.canonicalCharacters, limit: allowed) <= allowed { return 0.75 }
        }
        // Three letters forgive only swapped letters ("gpa"), or every short word would match.
        if n == 3, m == 3, typed.characters.sorted() == word.characters.sorted(),
           distance(typed.characters, word.characters, limit: 1) == 1 { return 0.75 }
        return 0
    }

    /// Lowercase words without accents or punctuation, with a plain plural "s" removed.
    static func tokens(_ text: String) -> [String] {
        normalise(text).split(separator: " ").map { singular(String($0)) }
    }

    static func normalise(_ text: String) -> String {
        // "don’t" is one word, not "don" and "t".
        let folded = text.filter { $0 != "'" && $0 != "\u{2019}" }
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
        let cleaned = folded.unicodeScalars.map { letters.contains($0) ? Character($0) : " " }
        return String(cleaned).split(separator: " ").joined(separator: " ")
    }

    private static let locale = Locale(identifier: "en_AU")
    private static let letters = CharacterSet.alphanumerics

    private static let invariantPlurals: Set<String> = ["always", "macos", "series"]

    private static func singular(_ word: String) -> String {
        guard word.count > 3, word.hasSuffix("s"), !invariantPlurals.contains(word),
              !["ss", "us", "is"].contains(where: word.hasSuffix) else { return word }
        if word.hasSuffix("ies") { return String(word.dropLast(3)) + "y" }
        if ["ches", "shes", "xes", "zes"].contains(where: word.hasSuffix) {
            return String(word.dropLast(2))
        }
        return String(word.dropLast())
    }

    private static func canonical(_ word: String) -> String { synonymIndex[word] ?? word }


    /// Words that ask for something rather than name it: "how do I turn off the…". Singular forms.
    static let stopwords: Set<String> = [
        "a", "an", "the", "to", "of", "for", "in", "on", "at", "by", "with", "and", "or", "from", "into",
        "i", "me", "my", "we", "you", "your", "it", "its", "is", "are", "be", "can", "could", "would",
        "should", "how", "do", "doe", "did", "where", "what", "which", "why", "want", "need", "wanna", "please",
        "make", "set", "change", "adjust", "turn", "get", "remove", "delete", "add", "put", "use", "using",
        "setting", "option", "preference", "there", "no", "not", "off", "enable", "enabled", "disable",
        "disabled", "show", "hide", "toggle", "stop", "all", "more", "less", "any", "some", "so", "that", "this",
        "find", "when", "let", "just", "too", "very", "way", "tessera", "one", "thing",
        "dont", "doesnt", "didnt", "isnt", "cant", "wont", "im", "ive",
    ]

    /// Each group's first word stands for the whole group. Singular forms, as `tokens` produces them.
    static let synonyms: [[String]] = [
        ["gap", "spacing", "space", "gutter", "between", "spaced", "apart"],
        ["padding", "margin", "inset", "edge", "border"],
        ["window", "frame"],
        ["app", "application", "program"],
        ["display", "monitor", "screen"],
        ["colour", "color", "hue", "palette"],
        ["centre", "center", "middle"],
        ["grey", "gray"],
        ["behaviour", "behavior"],
        ["shortcut", "hotkey", "keybinding", "keybind", "binding", "keystroke"],
        ["column", "col", "row"],
        ["tile", "tiled", "tiling", "tiler"],
        ["snap", "snapping", "snapped", "move", "moving", "place", "placement"],
        ["speed", "fast", "faster", "slow", "slower", "quick", "quicker", "duration", "instant"],
        ["animation", "animate", "animated", "motion", "glide", "transition", "spring"],
        ["launch", "startup", "login", "boot", "autostart", "autolaunch", "logon"],
        ["update", "upgrade", "sparkle", "version", "release"],
        ["opacity", "transparency", "transparent", "opaque", "translucent", "alpha"],
        ["size", "bigger", "smaller", "large", "larger", "small", "big", "scale"],
        ["exclude", "excluded", "ignore", "ignored", "blacklist", "blocklist", "except", "exception"],
        ["reset", "default", "restore", "factory"],
        ["appearance", "dark", "light", "theme"],
        ["learn", "learned", "learnt", "remember", "memory", "split"],
        ["tip", "hint", "help", "guide", "tutorial"],
        ["message", "hud", "notification", "toast", "banner", "popup"],
        ["dim", "dimming", "darken", "shade", "shadow"],
        ["label", "caption", "text", "name"],
        ["export", "backup", "save"],
        ["import", "load"],
        ["cli", "terminal", "command"],
        ["menu", "menubar", "statusbar", "tray"],
        ["preview", "ghost", "outline"],
        ["voiceover", "accessibility", "announce", "screenreader"],
    ]

    private static let synonymIndex: [String: String] = {
        var index: [String: String] = [:]
        for group in synonyms { for word in group { index[word] = index[word] ?? group[0] } }
        return index
    }()
}

private extension String {
    /// "excludedApps" → "excluded Apps", so a pane key reads as words.
    var splitCamelCase: String {
        reduce(into: "") { out, c in if c.isUppercase, !out.isEmpty { out.append(" ") }; out.append(c) }
    }
}
