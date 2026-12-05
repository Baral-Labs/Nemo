import Foundation

/// Turns what someone typed into a safe SQLite FTS5 `MATCH` expression.
public enum FullTextQuery {
    /// Lowercased word tokens of `text` (letters and numbers; everything else separates words).
    public static func terms(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    /// `"foo"* AND "bar"*`: every word must match, the last (or each) as a prefix so results appear while typing.
    /// `nil` when `text` has no searchable words. Punctuation and FTS operators in the input are neutralised.
    public static func match(_ text: String, maxTerms: Int = 12) -> String? {
        let tokens = Array(terms(text).prefix(maxTerms))
        guard !tokens.isEmpty else { return nil }
        return tokens.map { "\"\($0)\"*" }.joined(separator: " AND ")
    }
}

/// One-line excerpts around a match, for result rows.
public enum TextSnippet {
    /// `text` collapsed to one line.
    public static func collapsed(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// A window of roughly `radius` characters either side of the first match of any of `terms`, on one line with
    /// “…” where text is cut off. `nil` when nothing matches.
    public static func around(_ terms: [String], in text: String, radius: Int = 60) -> String? {
        let line = collapsed(text)
        guard !line.isEmpty else { return nil }
        var best: Range<String.Index>?
        for term in terms where !term.isEmpty {
            guard let found = line.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
            if best == nil || found.lowerBound < best!.lowerBound { best = found }
        }
        guard let match = best else { return nil }
        var start = line.index(match.lowerBound, offsetBy: -radius, limitedBy: line.startIndex) ?? line.startIndex
        var end = line.index(match.upperBound, offsetBy: radius, limitedBy: line.endIndex) ?? line.endIndex
        // Cut at word boundaries where possible so words aren't split.
        if start > line.startIndex, let space = line[start..<match.lowerBound].firstIndex(of: " ") { start = line.index(after: space) }
        if end < line.endIndex, let space = line[match.upperBound..<end].lastIndex(of: " ") { end = space }
        var snippet = String(line[start..<end])
        if start > line.startIndex { snippet = "…" + snippet }
        if end < line.endIndex { snippet += "…" }
        return snippet
    }

    /// The first `limit` characters of `text` as one line.
    public static func leading(_ text: String, limit: Int = 120) -> String {
        let line = collapsed(text)
        return line.count > limit ? String(line.prefix(limit)) + "…" : line
    }
}
