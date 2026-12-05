import Foundation

/// An append-only JSON Lines record of every tool call, kept on this Mac only.
public final class AuditLog: @unchecked Sendable {
    public struct Entry: Codable, Sendable, Equatable {
        public enum Outcome: String, Codable, Sendable {
            /// Ran without asking (read tools, or always-allowed write tools).
            case automatic
            /// Ran after the user approved it.
            case approved
            case denied
            case failed
        }

        public var date: Date
        public var tool: String
        public var risk: ToolRisk
        public var arguments: String
        public var outcome: Outcome
        /// The first part of the result or error.
        public var result: String

        public init(date: Date = .now, tool: String, risk: ToolRisk, arguments: String, outcome: Outcome, result: String) {
            self.date = date
            self.tool = tool
            self.risk = risk
            self.arguments = arguments
            self.outcome = outcome
            self.result = result
        }
    }

    private let url: URL?
    private let maxBytes: Int
    private let lock = NSLock()
    private var memory: [Entry] = []
    /// Bytes in the current file, tracked in memory so each record doesn't stat the disk.
    /// `nil` until the first write reads the size once.
    private var fileSize: Int?

    /// `url` is the log file; `nil` keeps entries in memory (tests). When the file passes `maxBytes`
    /// it is moved to `<name>.1` and a new one is started.
    public init(url: URL?, maxBytes: Int = 2_000_000) {
        self.url = url
        self.maxBytes = maxBytes
    }

    public func record(_ entry: Entry) {
        var entry = entry
        entry.result = String(entry.result.prefix(500))
        entry.arguments = String(entry.arguments.prefix(2_000))
        lock.withLock {
            guard let url else { memory.append(entry); return }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = .sortedKeys
            guard var line = try? encoder.encode(entry) else { return }
            line.append(0x0A)
            let manager = FileManager.default
            var size: Int
            if let known = fileSize {
                size = known
            } else {
                try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                size = (try? manager.attributesOfItem(atPath: url.path))?[.size] as? Int ?? 0
            }
            if size > maxBytes {
                let old = url.appendingPathExtension("1")
                try? manager.removeItem(at: old)
                try? manager.moveItem(at: url, to: old)
                size = 0
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                let end = (try? handle.seekToEnd()).map(Int.init) ?? size
                guard (try? handle.write(contentsOf: line)) != nil else { return }
                fileSize = end + line.count
            } else {
                guard (try? line.write(to: url, options: .atomic)) != nil else { return }
                fileSize = line.count
            }
        }
    }

    /// Entries newest last: from memory, or read back from the file.
    public func entries() -> [Entry] {
        lock.withLock {
            guard let url else { return memory }
            guard let data = try? Data(contentsOf: url) else { return [] }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return data.split(separator: 0x0A).compactMap { try? decoder.decode(Entry.self, from: Data($0)) }
        }
    }
}
