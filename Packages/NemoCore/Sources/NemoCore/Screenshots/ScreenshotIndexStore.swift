import Foundation

/// An image in the index with the text read from it.
public struct IndexedScreenshot: Equatable, Sendable {
    public let file: ScreenshotFile
    public let text: String
    public let indexedAt: Date
    /// Reading the image failed (corrupt or unsupported); kept so an unchanged file isn't retried every scan.
    public let failed: Bool

    public var path: String { file.path }
    public var name: String { file.name }
}

public struct ScreenshotSearchHit: Equatable, Sendable {
    public let screenshot: IndexedScreenshot
    /// One line of the recognised text around the match (or its start when nothing specific matched).
    public let snippet: String
    public let score: Double
}

/// The text recognised in screenshots, in a SQLite database with an FTS5 index. Only text and file facts are kept;
/// thumbnails are made on demand. Safe to use from any thread.
public final class ScreenshotIndexStore: @unchecked Sendable {
    public static let maxTextLength = 200_000

    private let database: SQLiteDatabase
    private let lock = NSLock()
    private let now: @Sendable () -> Date

    private static let schema = """
        CREATE TABLE IF NOT EXISTS shots(
            seq INTEGER PRIMARY KEY AUTOINCREMENT,
            path TEXT NOT NULL UNIQUE,
            size INTEGER NOT NULL,
            modified REAL NOT NULL,
            text TEXT NOT NULL,
            indexed REAL NOT NULL,
            failed INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS shots_modified ON shots(modified);
        CREATE VIRTUAL TABLE IF NOT EXISTS shots_fts USING fts5(name, text, tokenize = 'unicode61 remove_diacritics 2');
        """

    private static let columns = "path, size, modified, text, indexed, failed"

    /// Opens (creating when needed) `directory/screenshots.sqlite`; a damaged database is set aside and replaced.
    public init(directory: URL, now: @escaping @Sendable () -> Date = { .now }) throws {
        database = try StoreDatabase.open(at: directory.appending(path: "screenshots.sqlite"), schema: Self.schema)
        self.now = now
    }

    // MARK: Reading

    /// Every indexed file (failed ones included), for comparing with the folder.
    public func files() throws -> [ScreenshotFile] {
        try locked {
            try database.query("SELECT path, size, modified FROM shots") { row in
                row.text(0).map { ScreenshotFile(path: $0, size: row.int(1), modified: Date(timeIntervalSince1970: row.double(2))) }
            }
        }
    }

    public func screenshot(path: String) throws -> IndexedScreenshot? {
        try locked {
            try database.query("SELECT \(Self.columns) FROM shots WHERE path = ?", values: [.text(path)], Self.screenshot).first
        }
    }

    /// Images whose text was read, i.e. what is searchable.
    public func count() throws -> Int {
        try locked { Int(try database.query("SELECT COUNT(*) FROM shots WHERE failed = 0") { $0.int(0) }.first ?? 0) }
    }

    /// When the most recent image was indexed.
    public func lastIndexed() throws -> Date? {
        try locked {
            try database.query("SELECT MAX(indexed) FROM shots") { $0.isNull(0) ? nil : Date(timeIntervalSince1970: $0.double(0)) }.first
        }
    }

    /// Newest images first.
    public func recent(limit: Int = 30) throws -> [IndexedScreenshot] {
        try locked {
            try database.query("SELECT \(Self.columns) FROM shots WHERE failed = 0 ORDER BY modified DESC, seq DESC LIMIT ?",
                               values: [.int(Int64(max(limit, 0)))], Self.screenshot)
        }
    }

    /// Images whose name or text contains every word of `query` (the last may be unfinished), best match first,
    /// newer first among equals. A query with no words lists the newest images.
    public func search(_ query: String, limit: Int = 30) throws -> [ScreenshotSearchHit] {
        guard let match = FullTextQuery.match(query) else {
            return try recent(limit: limit).map { ScreenshotSearchHit(screenshot: $0, snippet: TextSnippet.leading($0.text), score: 0) }
        }
        let terms = FullTextQuery.terms(query)
        let rows: [(IndexedScreenshot, Double)] = try locked {
            try database.query("""
                SELECT s.path, s.size, s.modified, s.text, s.indexed, s.failed, bm25(shots_fts, 2.0, 1.0)
                FROM shots_fts JOIN shots s ON s.seq = shots_fts.rowid
                WHERE shots_fts MATCH ? AND s.failed = 0
                ORDER BY bm25(shots_fts, 2.0, 1.0), s.modified DESC LIMIT ?
                """, values: [.text(match), .int(Int64(max(limit, 0)))]) { row in
                Self.screenshot(row).map { ($0, row.double(6)) }
            }
        }
        return rows.map { shot, score in
            ScreenshotSearchHit(screenshot: shot, snippet: TextSnippet.around(terms, in: shot.text) ?? TextSnippet.leading(shot.text), score: score)
        }
    }

    // MARK: Writing

    /// Stores the text read from `file`, replacing an earlier version of the same path.
    public func upsert(_ file: ScreenshotFile, text: String, failed: Bool = false) throws {
        let stored = failed ? "" : String(text.prefix(Self.maxTextLength))
        try locked {
            try database.transaction {
                let date = now().timeIntervalSince1970
                let existing = try database.query("SELECT seq FROM shots WHERE path = ?", values: [.text(file.path)]) { $0.int(0) }.first
                let seq: Int64
                if let existing {
                    seq = existing
                    try database.run("UPDATE shots SET size = ?, modified = ?, text = ?, indexed = ?, failed = ? WHERE seq = ?",
                                     [.int(file.size), .double(file.modified.timeIntervalSince1970), .text(stored), .double(date), .int(failed ? 1 : 0), .int(seq)])
                    try database.run("DELETE FROM shots_fts WHERE rowid = ?", [.int(seq)])
                } else {
                    seq = try database.run("INSERT INTO shots(path, size, modified, text, indexed, failed) VALUES (?, ?, ?, ?, ?, ?)",
                                           [.text(file.path), .int(file.size), .double(file.modified.timeIntervalSince1970), .text(stored), .double(date), .int(failed ? 1 : 0)])
                }
                if !failed {
                    try database.run("INSERT INTO shots_fts(rowid, name, text) VALUES (?, ?, ?)", [.int(seq), .text(file.name), .text(stored)])
                }
            }
        }
    }

    public func remove(paths: [String]) throws {
        guard !paths.isEmpty else { return }
        try locked {
            try database.transaction {
                for path in paths { try delete(path: path) }
            }
        }
    }

    /// Re-points an entry at its new path, keeping the recognised text.
    public func rename(from old: String, to new: String) throws {
        try locked {
            try database.transaction {
                guard let seq = try database.query("SELECT seq FROM shots WHERE path = ?", values: [.text(old)], { $0.int(0) }).first else { return }
                try delete(path: new)
                try database.run("UPDATE shots SET path = ? WHERE seq = ?", [.text(new), .int(seq)])
                let text = try database.query("SELECT text, failed FROM shots WHERE seq = ?", values: [.int(seq)]) { ($0.text(0) ?? "", $0.int(1)) }.first
                try database.run("DELETE FROM shots_fts WHERE rowid = ?", [.int(seq)])
                if let text, text.1 == 0 {
                    try database.run("INSERT INTO shots_fts(rowid, name, text) VALUES (?, ?, ?)", [.int(seq), .text((new as NSString).lastPathComponent), .text(text.0)])
                }
            }
        }
    }

    /// Applies the deletions and renames of a plan in one go.
    public func apply(_ plan: ScreenshotIndexPlan) throws {
        try locked {
            try database.transaction {
                for path in plan.toRemove { try delete(path: path) }
            }
        }
        for move in plan.renames { try rename(from: move.from, to: move.to) }
    }

    /// Forgets everything.
    public func clear() throws {
        try locked {
            try database.transaction {
                try database.run("DELETE FROM shots")
                try database.run("DELETE FROM shots_fts")
            }
        }
    }

    // MARK: Internals

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func delete(path: String) throws {
        guard let seq = try database.query("SELECT seq FROM shots WHERE path = ?", values: [.text(path)], { $0.int(0) }).first else { return }
        try database.run("DELETE FROM shots_fts WHERE rowid = ?", [.int(seq)])
        try database.run("DELETE FROM shots WHERE seq = ?", [.int(seq)])
    }

    private static func screenshot(_ row: SQLiteDatabase.Row) -> IndexedScreenshot? {
        guard let path = row.text(0) else { return nil }
        return IndexedScreenshot(
            file: ScreenshotFile(path: path, size: row.int(1), modified: Date(timeIntervalSince1970: row.double(2))),
            text: row.text(3) ?? "",
            indexedAt: Date(timeIntervalSince1970: row.double(4)),
            failed: row.int(5) != 0
        )
    }
}
