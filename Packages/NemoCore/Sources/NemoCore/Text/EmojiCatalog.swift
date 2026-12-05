import Foundation

public struct Emoji: Hashable, Sendable {
    public let character: String
    public let name: String
    /// Unicode category, e.g. "Smileys & People".
    public let group: String

    public init(character: String, name: String, group: String = "Emoji") {
        self.character = character
        self.name = name
        self.group = group
    }
}

public struct EmojiGroup: Sendable, Identifiable {
    public let name: String
    public let emoji: [Emoji]
    public var id: String { name }
}

/// Searchable emoji list in Unicode category order (from the bundled `EmojiGroups.txt`).
/// When the caller supplies the system's localized names, those replace the Unicode names and
/// emoji the system doesn't know (too new to render) are left out.
public struct EmojiCatalog: Sendable {
    public let emoji: [Emoji]

    public init(emoji: [Emoji]) {
        self.emoji = emoji
    }

    public init(names: [String: String]?) {
        self.init(names: names, bundled: Self.bundledEmoji)
    }

    init(names: [String: String]?, bundled: [Emoji]) {
        guard let names, !names.isEmpty else {
            emoji = bundled.isEmpty ? Self.unicodeEmoji() : bundled
            return
        }
        guard !bundled.isEmpty else {
            emoji = names
                .map { Emoji(character: $0.key, name: $0.value.lowercased()) }
                .sorted { Self.sortKey($0.character).lexicographicallyPrecedes(Self.sortKey($1.character)) }
            return
        }
        let byKey = Dictionary(names.map { (Self.normalized($0.key), $0) }, uniquingKeysWith: { first, _ in first })
        emoji = bundled.compactMap { item in
            guard let (character, name) = byKey[Self.normalized(item.character)] else { return nil }
            return Emoji(character: character, name: name.lowercased(), group: item.group)
        }
    }

    /// Consecutive runs of the same group, in catalog order.
    public var groups: [EmojiGroup] {
        var result: [EmojiGroup] = []
        var current: [Emoji] = []
        for item in emoji {
            if let last = current.last, last.group != item.group {
                result.append(EmojiGroup(name: last.group, emoji: current))
                current = []
            }
            current.append(item)
        }
        if let last = current.last { result.append(EmojiGroup(name: last.group, emoji: current)) }
        return result
    }

    /// Parses `EmojiGroups.txt`: `@Group` lines start a group, then `emoji<TAB>name` lines; `#` lines are comments.
    public static func parse(_ text: String) -> [Emoji] {
        var group = "Emoji"
        var result: [Emoji] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("#") { continue }
            if line.hasPrefix("@") {
                group = String(line.dropFirst())
                continue
            }
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2 else { continue }
            result.append(Emoji(character: String(parts[0]), name: String(parts[1]), group: group))
        }
        return result
    }

    static let bundledEmoji: [Emoji] = {
        guard let url = Bundle.module.url(forResource: "EmojiGroups", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parse(text)
    }()

    static func normalized(_ character: String) -> String {
        character.replacingOccurrences(of: "\u{FE0F}", with: "")
    }

    /// Common chat shorthands that don't appear in emoji names.
    static let aliases: [String: [String]] = [
        "love": ["❤️", "😍", "🥰", "😘"],
        "lol": ["😂", "🤣"],
        "haha": ["😂", "😄"],
        "ok": ["👌", "👍", "✅"],
        "+1": ["👍"],
        "yes": ["👍", "✅"],
        "no": ["👎", "❌", "🙅"],
        "party": ["🎉", "🥳", "🎊"],
        "celebrate": ["🎉", "🥳", "🍾"],
        "thanks": ["🙏", "🙌"],
        "please": ["🙏"],
        "fire": ["🔥"],
        "lit": ["🔥"],
        "done": ["✅", "✔️"],
        "check": ["✅", "✔️", "☑️"],
        "shrug": ["🤷", "🤷‍♂️", "🤷‍♀️"],
        "facepalm": ["🤦", "🤦‍♂️", "🤦‍♀️"],
        "sad": ["😢", "😭", "😞"],
        "cry": ["😢", "😭"],
        "happy": ["😀", "😊", "😄"],
        "smile": ["😊", "😄", "🙂"],
        "angry": ["😠", "😡"],
        "think": ["🤔"],
        "eyes": ["👀"],
        "ship": ["🚀", "🚢"],
        "launch": ["🚀"],
        "bug": ["🐛", "🐞"],
        "money": ["💰", "💵", "🤑"],
        "idea": ["💡"],
        "warning": ["⚠️"],
        "star": ["⭐️", "🌟"],
        "perfect": ["💯", "👌"],
    ]

    /// Ranks: exact name, name prefix, word prefix, alias, substring.
    public func search(_ query: String, limit: Int = 200) -> [Emoji] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return Array(emoji.prefix(limit)) }
        let terms = q.split(separator: " ").map(String.init)
        let aliasHits = Set(Self.aliases.filter { key, _ in q.count >= 2 && key.hasPrefix(q) }.flatMap(\.value))

        var scored: [(score: Int, index: Int, emoji: Emoji)] = []
        for (index, item) in emoji.enumerated() {
            let words = item.name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            var score = 0
            if item.name == q {
                score = 100
            } else if item.name.hasPrefix(q) {
                score = 80
            } else if terms.allSatisfy({ term in words.contains { $0.hasPrefix(term) } }) {
                score = 60
            } else if aliasHits.contains(item.character) || aliasHits.contains(item.character.replacingOccurrences(of: "\u{FE0F}", with: "")) {
                score = 50
            } else if terms.allSatisfy({ item.name.contains($0) }) {
                score = 20
            }
            if score > 0 { scored.append((score, index, item)) }
        }
        // Keep alias results even when the system names spell the character with/without FE0F.
        let found = Set(scored.map { $0.emoji.character.replacingOccurrences(of: "\u{FE0F}", with: "") })
        var extra: [(Int, Int, Emoji)] = []
        for character in aliasHits where !found.contains(character.replacingOccurrences(of: "\u{FE0F}", with: "")) {
            extra.append((50, Int.max, Emoji(character: character, name: q)))
        }
        return (scored + extra)
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .prefix(limit)
            .map(\.emoji)
    }

    private static func sortKey(_ string: String) -> [UInt32] {
        string.unicodeScalars.map(\.value)
    }

    static func unicodeEmoji() -> [Emoji] {
        let ranges: [ClosedRange<UInt32>] = [0x2600...0x27BF, 0x1F300...0x1F5FF, 0x1F600...0x1F64F, 0x1F680...0x1F6FF, 0x1F900...0x1FAFF]
        var result: [Emoji] = []
        for range in ranges {
            for value in range {
                guard let scalar = Unicode.Scalar(value),
                      scalar.properties.isEmojiPresentation,
                      let name = scalar.properties.name else { continue }
                result.append(Emoji(character: String(scalar), name: name.lowercased()))
            }
        }
        return result
    }
}
