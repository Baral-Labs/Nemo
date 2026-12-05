import Foundation

/// One of Nemo's own markdown notes. Deleted notes stay in the store as tombstones (empty body) so a future sync can
/// tell a deletion from a note it hasn't seen yet.
public struct Note: Sendable, Hashable, Identifiable {
    public let id: UUID
    public var body: String
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?

    public init(id: UUID = UUID(), body: String, createdAt: Date, updatedAt: Date, deletedAt: Date? = nil) {
        self.id = id
        self.body = body
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    public var isDeleted: Bool { deletedAt != nil }

    /// The first non-empty line without markdown heading marks, or “Untitled”.
    public var title: String { Self.title(of: body) }

    /// The text after the title line, as one line, for a result row's subtitle.
    public var preview: String { Self.preview(of: body) }

    public static let keyPrefix = "note:"
    public var stableKey: String { Self.keyPrefix + id.uuidString }

    public static func id(fromKey key: String) -> UUID? {
        guard key.hasPrefix(keyPrefix) else { return nil }
        return UUID(uuidString: String(key.dropFirst(keyPrefix.count)))
    }

    public static let untitled = "Untitled"
    static let maxTitleLength = 120

    static func titleLine(of body: String) -> (line: Substring, rest: Substring)? {
        var remaining = Substring(body)
        while !remaining.isEmpty {
            let end = remaining.firstIndex(where: \.isNewline) ?? remaining.endIndex
            let line = remaining[remaining.startIndex..<end]
            let rest = end < remaining.endIndex ? remaining[remaining.index(after: end)...] : remaining[end...]
            if !line.allSatisfy(\.isWhitespace) { return (line, rest) }
            remaining = rest
        }
        return nil
    }

    public static func title(of body: String) -> String {
        guard let (line, _) = titleLine(of: body) else { return untitled }
        var text = line.drop(while: { $0 == "#" || $0.isWhitespace })
        text = text.drop(while: { $0 == ">" || $0 == "-" || $0 == "*" || $0.isWhitespace })
        let title = String(text).trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return String(line).trimmingCharacters(in: .whitespaces) }
        return title.count > maxTitleLength ? String(title.prefix(maxTitleLength)) + "…" : title
    }

    public static func preview(of body: String) -> String {
        guard let (_, rest) = titleLine(of: body) else { return "" }
        return TextSnippet.leading(String(rest))
    }
}

/// A search result: the note, an excerpt around the match and its relevance (lower is better, as SQLite's bm25).
public struct NoteSearchHit: Sendable, Hashable, Identifiable {
    public let note: Note
    public let snippet: String
    public let score: Double
    public var id: UUID { note.id }
}

public enum NoteStoreError: Error, Equatable, LocalizedError {
    case bodyTooLong(limit: Int)

    public var errorDescription: String? {
        switch self {
        case .bodyTooLong(let limit): "A note can hold at most \(limit.formatted()) characters."
        }
    }
}
