import Foundation

/// Looks up the definition of a word. The macOS implementation (DictionaryServices) lives in the app target.
public protocol DefinitionProvider: Sendable {
    /// The definition text of `term`, or `nil` when the dictionaries have no entry for it.
    func definition(for term: String) -> String?
}

public enum DictionaryResult: Equatable, Sendable {
    /// Nothing to look up yet.
    case empty
    /// `word` is the form the dictionary matched, which can differ from what was typed (punctuation trimmed).
    case found(word: String, definition: String)
    case notFound(typed: String)

    public var definition: String? {
        if case .found(_, let definition) = self { definition } else { nil }
    }
}

public enum DictionaryLookup {
    /// Upper bound for a definition kept for display and copying.
    public static let maxDefinitionLength = 50_000

    /// Looks up `input` as typed, then with leading and trailing punctuation trimmed ("serendipity?!" → "serendipity").
    public static func lookup(_ input: String, using provider: some DefinitionProvider) -> DictionaryResult {
        let typed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return .empty }
        var candidates = [typed]
        let trimmed = trimPunctuation(typed)
        if !trimmed.isEmpty, trimmed != typed { candidates.append(trimmed) }
        for candidate in candidates {
            if let text = provider.definition(for: candidate) {
                let definition = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !definition.isEmpty {
                    return .found(word: candidate, definition: String(definition.prefix(maxDefinitionLength)))
                }
            }
        }
        return .notFound(typed: typed)
    }

    /// Removes punctuation, symbols and whitespace from both ends, keeping inner characters such as the hyphen in "well-known".
    public static func trimPunctuation(_ text: String) -> String {
        var junk = CharacterSet.punctuationCharacters
        junk.formUnion(.symbols)
        junk.formUnion(.whitespacesAndNewlines)
        return text.trimmingCharacters(in: junk)
    }
}

/// Recognizes dictionary phrasing typed in the root search ("define serendipity").
public enum DictionaryQuery {
    private static let prefixes = ["define", "definition of", "meaning of"]

    /// The word after a leading `define`, `definition of` or `meaning of`; `nil` when the query doesn't start that way
    /// or has no word yet.
    public static func word(in query: String) -> String? {
        let text = query.drop { $0.isWhitespace }
        for prefix in prefixes {
            guard text.lowercased().hasPrefix(prefix) else { continue }
            let rest = text.dropFirst(prefix.count)
            // Needs a separator, so "defined" or "definitions" don't count.
            guard rest.first?.isWhitespace == true else { continue }
            let word = rest.trimmingCharacters(in: .whitespacesAndNewlines)
            return word.isEmpty ? nil : word
        }
        return nil
    }

    /// First line of a definition without the headword's markup, for a one-line row subtitle.
    public static func summary(of definition: String, limit: Int = 120) -> String {
        let line = definition.split(whereSeparator: \.isNewline).first.map(String.init) ?? definition
        let collapsed = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.count > limit ? String(collapsed.prefix(limit)) + "…" : collapsed
    }
}
