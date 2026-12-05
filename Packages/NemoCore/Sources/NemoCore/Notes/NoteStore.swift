import Foundation

/// Nemo's notes in a SQLite database with an FTS5 index, safe to use from any thread or from two app copies at once.
///
/// Every note has a UUID and created/updated timestamps; deleting keeps a tombstone (see `Note`), and `changes(since:)`
/// reports edits and deletions in order, which is all a sync layer needs.
public final class NoteStore: @unchecked Sendable {
    public static let maxBodyLength = 1_000_000

    private let database: SQLiteDatabase
    private let lock = NSLock()
    private let now: @Sendable () -> Date

    private static let schema = """
        CREATE TABLE IF NOT EXISTS notes(
            seq INTEGER PRIMARY KEY AUTOINCREMENT,
            id TEXT NOT NULL UNIQUE,
            body TEXT NOT NULL,
            created REAL NOT NULL,
            updated REAL NOT NULL,
            deleted REAL
        );
        CREATE INDEX IF NOT EXISTS notes_updated ON notes(updated);
        CREATE VIRTUAL TABLE IF NOT EXISTS notes_fts USING fts5(title, body, tokenize = 'unicode61 remove_diacritics 2');
        """

    private static let columns = "id, body, created, updated, deleted"

    /// Opens (creating when needed) `directory/notes.sqlite`; a damaged database is set aside and replaced.
    public init(directory: URL, now: @escaping @Sendable () -> Date = { .now }) throws {
        database = try StoreDatabase.open(at: directory.appending(path: "notes.sqlite"), schema: Self.schema)
        self.now = now
    }

    // MARK: Reading

    public func note(id: UUID) throws -> Note? {
        try locked {
            try database.query("SELECT \(Self.columns) FROM notes WHERE id = ? AND deleted IS NULL",
                               values: [.text(id.uuidString)], Self.note).first
        }
    }

    /// Live notes, most recently edited first.
    public func recent(limit: Int = 50) throws -> [Note] {
        try locked {
            try database.query("SELECT \(Self.columns) FROM notes WHERE deleted IS NULL ORDER BY updated DESC, seq DESC LIMIT ?",
                               values: [.int(Int64(max(limit, 0)))], Self.note)
        }
    }

    public func count() throws -> Int {
        try locked {
            Int(try database.query("SELECT COUNT(*) FROM notes WHERE deleted IS NULL") { $0.int(0) }.first ?? 0)
        }
    }

    /// Notes containing every word of `query` (the last word may be unfinished), best match first; title matches
    /// count five times as much as body matches. A query with no words lists recent notes.
    public func search(_ query: String, limit: Int = 50) throws -> [NoteSearchHit] {
        guard let match = FullTextQuery.match(query) else {
            return try recent(limit: limit).map { NoteSearchHit(note: $0, snippet: $0.preview, score: 0) }
        }
        let terms = FullTextQuery.terms(query)
        let rows: [(Note, Double)] = try locked {
            try database.query("""
                SELECT n.id, n.body, n.created, n.updated, n.deleted, bm25(notes_fts, 5.0, 1.0)
                FROM notes_fts JOIN notes n ON n.seq = notes_fts.rowid
                WHERE notes_fts MATCH ? AND n.deleted IS NULL
                ORDER BY bm25(notes_fts, 5.0, 1.0), n.updated DESC LIMIT ?
                """, values: [.text(match), .int(Int64(max(limit, 0)))]) { row in
                Self.note(row).map { ($0, row.double(5)) }
            }
        }
        return rows.map { note, score in
            // Prefer an excerpt from the text below the title, which the row already shows.
            let snippet = TextSnippet.around(terms, in: String(Note.titleLine(of: note.body)?.rest ?? ""))
                ?? TextSnippet.around(terms, in: note.body)
                ?? note.preview
            return NoteSearchHit(note: note, snippet: snippet, score: score)
        }
    }

    /// Everything edited or deleted after `date` (all notes for `nil`), oldest change first, tombstones included.
    public func changes(since date: Date? = nil) throws -> [Note] {
        try locked {
            try database.query("SELECT \(Self.columns) FROM notes WHERE updated > ? ORDER BY updated, seq",
                               values: [.double(date?.timeIntervalSince1970 ?? -Double.greatestFiniteMagnitude)], Self.note)
        }
    }

    public func tombstones() throws -> [Note] {
        try locked { try database.query("SELECT \(Self.columns) FROM notes WHERE deleted IS NOT NULL ORDER BY deleted", Self.note) }
    }

    // MARK: Writing

    /// Adds a note. `id` is only given when importing a note from elsewhere.
    @discardableResult
    public func create(body: String, id: UUID = UUID()) throws -> Note {
        try Self.validate(body)
        return try locked {
            let date = now()
            let note = Note(id: id, body: body, createdAt: date, updatedAt: date)
            try database.transaction {
                let seq = try database.run("INSERT INTO notes(id, body, created, updated) VALUES (?, ?, ?, ?)",
                                           [.text(id.uuidString), .text(body), .double(date.timeIntervalSince1970), .double(date.timeIntervalSince1970)])
                try index(seq: seq, body: body)
            }
            return note
        }
    }

    /// Replaces a note's text; `nil` when the note doesn't exist or was deleted. Unchanged text keeps the old timestamp.
    @discardableResult
    public func update(id: UUID, body: String) throws -> Note? {
        try Self.validate(body)
        return try locked { try database.transaction { try replaceBody(id: id) { _ in body } } }
    }

    /// Saves an editor's `body`, which was based on the stored text `base`. Text appended to the note since then (by the
    /// agent or another window) is kept after the editor's text instead of being overwritten.
    @discardableResult
    public func update(id: UUID, body: String, basedOn base: String) throws -> Note? {
        try Self.validate(body)
        return try locked {
            try database.transaction {
                try replaceBody(id: id) { current in
                    guard current != base, current.hasPrefix(base) else { return body }
                    let added = String(current.dropFirst(base.count))
                    let joined = body.isEmpty || body.hasSuffix("\n") || added.hasPrefix("\n") ? body + added : body + "\n" + added
                    try Self.validate(joined)
                    return joined
                }
            }
        }
    }

    /// Adds `text` on a new line at the end of a note (read and written in one transaction, so two appends never lose each other).
    @discardableResult
    public func append(id: UUID, text: String) throws -> Note? {
        try locked {
            try database.transaction {
                try replaceBody(id: id) { current in
                    let joined = current.isEmpty || current.hasSuffix("\n") ? current + text : current + "\n" + text
                    try Self.validate(joined)
                    return joined
                }
            }
        }
    }

    /// Deletes a note, keeping an empty tombstone. `false` when there was nothing to delete.
    @discardableResult
    public func delete(id: UUID) throws -> Bool {
        try locked {
            try database.transaction {
                guard let (seq, _) = try row(id: id) else { return false }
                let date = now().timeIntervalSince1970
                try database.run("UPDATE notes SET body = '', deleted = ?, updated = ? WHERE seq = ?", [.double(date), .double(date), .int(seq)])
                try database.run("DELETE FROM notes_fts WHERE rowid = ?", [.int(seq)])
                return true
            }
        }
    }

    /// Permanently removes tombstones deleted before `date`; call once every synced device has seen them.
    @discardableResult
    public func purgeTombstones(olderThan date: Date) throws -> Int {
        try locked {
            let count = try database.query("SELECT COUNT(*) FROM notes WHERE deleted IS NOT NULL AND deleted < ?",
                                           values: [.double(date.timeIntervalSince1970)]) { $0.int(0) }.first ?? 0
            try database.run("DELETE FROM notes WHERE deleted IS NOT NULL AND deleted < ?", [.double(date.timeIntervalSince1970)])
            return Int(count)
        }
    }

    // MARK: Internals

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private static func validate(_ body: String) throws {
        guard body.count <= maxBodyLength else { throw NoteStoreError.bodyTooLong(limit: maxBodyLength) }
    }

    private static func note(_ row: SQLiteDatabase.Row) -> Note? {
        guard let id = row.text(0).flatMap(UUID.init(uuidString:)) else { return nil }
        return Note(
            id: id,
            body: row.text(1) ?? "",
            createdAt: Date(timeIntervalSince1970: row.double(2)),
            updatedAt: Date(timeIntervalSince1970: row.double(3)),
            deletedAt: row.isNull(4) ? nil : Date(timeIntervalSince1970: row.double(4))
        )
    }

    /// The row number and text of a live note.
    private func row(id: UUID) throws -> (Int64, String)? {
        try database.query("SELECT seq, body FROM notes WHERE id = ? AND deleted IS NULL", values: [.text(id.uuidString)]) {
            ($0.int(0), $0.text(1) ?? "")
        }.first
    }

    private func replaceBody(id: UUID, _ transform: (String) throws -> String) throws -> Note? {
        guard let (seq, current) = try row(id: id) else { return nil }
        let body = try transform(current)
        if body != current {
            let date = now().timeIntervalSince1970
            try database.run("UPDATE notes SET body = ?, updated = ? WHERE seq = ?", [.text(body), .double(date), .int(seq)])
            try database.run("DELETE FROM notes_fts WHERE rowid = ?", [.int(seq)])
            try index(seq: seq, body: body)
        }
        return try database.query("SELECT \(Self.columns) FROM notes WHERE seq = ?", values: [.int(seq)], Self.note).first
    }

    private func index(seq: Int64, body: String) throws {
        try database.run("INSERT INTO notes_fts(rowid, title, body) VALUES (?, ?, ?)", [.int(seq), .text(Note.titleLine(of: body) == nil ? "" : Note.title(of: body)), .text(body)])
    }
}
