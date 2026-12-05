import Foundation

/// Root-search prefix for shell commands: `> ls -la` or `>ls`.
public enum ShellPrefix {
    public static let symbol: Character = ">"

    /// The command after a leading `>`, trimmed; `nil` when the query doesn't start with it.
    public static func command(in query: String) -> String? {
        let trimmed = query.drop { $0 == " " }
        guard trimmed.first == symbol else { return nil }
        return String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
    }
}

/// Recently run shell commands, newest first, without duplicates.
public struct ShellHistory: Equatable, Sendable {
    public private(set) var commands: [String]
    public var limit: Int {
        didSet { trim() }
    }

    public init(commands: [String] = [], limit: Int = 50) {
        self.commands = []
        self.limit = max(limit, 0)
        for command in commands.reversed() { record(command) }
    }

    /// Moves `command` to the front, adding it when new.
    public mutating func record(_ command: String) {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }
        commands.removeAll { $0 == command }
        commands.insert(command, at: 0)
        trim()
    }

    public mutating func remove(_ command: String) {
        commands.removeAll { $0 == command }
    }

    public mutating func clear() {
        commands.removeAll()
    }

    /// Commands containing every word of `query` (case-insensitive), newest first.
    public func matching(_ query: String) -> [String] {
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return commands }
        return commands.filter { command in
            let lower = command.lowercased()
            return words.allSatisfy { lower.contains($0) }
        }
    }

    private mutating func trim() {
        if commands.count > limit { commands.removeLast(commands.count - limit) }
    }
}

/// Captured process output that keeps only the most recent `limit` characters.
public struct ShellOutputBuffer: Equatable, Sendable {
    public private(set) var text = ""
    /// Earlier output was dropped to stay under the limit.
    public private(set) var isTruncated = false
    public let limit: Int
    /// Upper bound on `text.count`; characters can merge where chunks join (`\r` + `\n`).
    private var count = 0

    public init(limit: Int = 200_000) {
        self.limit = max(limit, 1)
    }

    /// Appends in time proportional to `chunk`: counting the whole text happens only near the
    /// limit, and trimming to three quarters of it leaves room before the next trim.
    public mutating func append(_ chunk: String) {
        text += chunk
        count += chunk.count
        guard count > limit else { return }
        count = text.count
        guard count > limit else { return }
        var tail = text.suffix(limit - limit / 4)
        // Start at a line boundary when one is near, so the first line isn't cut mid-way.
        if let newline = tail.firstIndex(of: "\n"), tail.distance(from: tail.startIndex, to: newline) < 400 {
            tail = tail[tail.index(after: newline)...]
        }
        text = String(tail)
        count = text.count
        isTruncated = true
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.isTruncated == rhs.isTruncated && lhs.limit == rhs.limit
    }
}

/// Decodes UTF-8 that arrives in arbitrary chunks, carrying a character split across chunks
/// over to the next one instead of replacing its halves with U+FFFD.
public struct UTF8ChunkDecoder: Sendable {
    private var pending: [UInt8] = []

    public init() {}

    public mutating func decode(_ chunk: some Sequence<UInt8>) -> String {
        var bytes = pending
        bytes.append(contentsOf: chunk)
        let complete = Self.completeLength(bytes)
        pending = Array(bytes[complete...])
        return String(decoding: bytes[..<complete], as: UTF8.self)
    }

    /// Decodes whatever is left at end of input; an incomplete character becomes U+FFFD.
    public mutating func finish() -> String {
        defer { pending = [] }
        return String(decoding: pending, as: UTF8.self)
    }

    /// Length of `bytes` without a trailing, incomplete multi-byte sequence.
    static func completeLength(_ bytes: [UInt8]) -> Int {
        var index = bytes.count
        while index > 0, bytes.count - index < 3 {
            let byte = bytes[index - 1]
            if byte & 0xC0 == 0x80 {
                index -= 1
                continue
            }
            let needed = switch byte {
            case 0xC2...0xDF: 2
            case 0xE0...0xEF: 3
            case 0xF0...0xF4: 4
            default: 1
            }
            return bytes.count - (index - 1) < needed ? index - 1 : bytes.count
        }
        return bytes.count
    }
}
