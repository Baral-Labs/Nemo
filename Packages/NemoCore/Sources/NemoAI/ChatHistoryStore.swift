import Foundation
import NemoCore

public struct ChatThread: Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var model: AIModelRef?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = UUID().uuidString, title: String, model: AIModelRef?, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.model = model
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// A short title derived from the first prompt.
    public static func title(for prompt: String) -> String {
        let line = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "New Chat" }
        return trimmed.count > 60 ? String(trimmed.prefix(59)) + "…" : trimmed
    }
}

/// Local, on-disk chat history. Nothing here is synced or sent anywhere.
public actor ChatHistoryStore {
    private let database: SQLiteDatabase

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try SQLiteDatabase(path: url.path(percentEncoded: false), writable: true, create: true)
        try database.execute("""
        PRAGMA journal_mode = WAL;
        PRAGMA foreign_keys = ON;
        CREATE TABLE IF NOT EXISTS chats (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            model TEXT,
            created REAL NOT NULL,
            updated REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS messages (
            id TEXT PRIMARY KEY,
            chat_id TEXT NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
            idx INTEGER NOT NULL,
            role TEXT NOT NULL,
            content TEXT NOT NULL,
            payload BLOB NOT NULL,
            created REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS messages_chat ON messages(chat_id, idx);
        CREATE INDEX IF NOT EXISTS chats_updated ON chats(updated DESC);
        """)
        self.database = database
    }

    private static func thread(_ row: SQLiteDatabase.Row) -> ChatThread? {
        guard let id = row.text(0) else { return nil }
        return ChatThread(id: id, title: row.text(1) ?? "", model: row.text(2).flatMap(AIModelRef.init(storageKey:)),
                          createdAt: Date(timeIntervalSince1970: row.double(3)),
                          updatedAt: Date(timeIntervalSince1970: row.double(4)))
    }

    public func chats(limit: Int = 200) throws -> [ChatThread] {
        try database.query("SELECT id, title, model, created, updated FROM chats ORDER BY updated DESC LIMIT ?",
                           bind: [Int64(limit)], Self.thread)
    }

    public func chat(id: String) throws -> ChatThread? {
        try database.query("SELECT id, title, model, created, updated FROM chats WHERE id = ?",
                           values: [.text(id)], Self.thread).first
    }

    /// Chats whose title or any message contains `text` (case-insensitive).
    public func search(_ text: String, limit: Int = 100) throws -> [ChatThread] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return try chats(limit: limit) }
        let escaped = trimmed.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
        let pattern = "%\(escaped)%"
        return try database.query("""
        SELECT id, title, model, created, updated FROM chats c
        WHERE c.title LIKE ?1 ESCAPE '\\'
           OR EXISTS (SELECT 1 FROM messages m WHERE m.chat_id = c.id AND m.content LIKE ?1 ESCAPE '\\')
        ORDER BY updated DESC LIMIT ?2
        """, values: [.text(pattern), .int(Int64(limit))], Self.thread)
    }

    @discardableResult
    public func createChat(id: String = UUID().uuidString, title: String, model: AIModelRef?, now: Date = Date()) throws -> ChatThread {
        let thread = ChatThread(id: id, title: title, model: model, createdAt: now, updatedAt: now)
        try database.run("INSERT INTO chats (id, title, model, created, updated) VALUES (?, ?, ?, ?, ?)", [
            .text(thread.id), .text(thread.title), model.map { .text($0.storageKey) } ?? .null,
            .double(now.timeIntervalSince1970), .double(now.timeIntervalSince1970),
        ])
        return thread
    }

    public func messages(in chatID: String) throws -> [ChatMessage] {
        let decoder = JSONDecoder()
        return try database.query("SELECT payload FROM messages WHERE chat_id = ? ORDER BY idx",
                                  values: [.text(chatID)]) { row in
            row.blob(0).flatMap { try? decoder.decode(ChatMessage.self, from: $0) }
        }
    }

    public func append(_ message: ChatMessage, to chatID: String) throws {
        let payload = try JSONEncoder().encode(message)
        let next = try database.query("SELECT COALESCE(MAX(idx), -1) + 1 FROM messages WHERE chat_id = ?",
                                      values: [.text(chatID)]) { $0.int(0) }.first ?? 0
        try database.run("""
        INSERT OR REPLACE INTO messages (id, chat_id, idx, role, content, payload, created) VALUES (?, ?, ?, ?, ?, ?, ?)
        """, [.text(message.id.uuidString), .text(chatID), .int(next), .text(message.role.rawValue),
              .text(message.content), .blob(payload), .double(message.createdAt.timeIntervalSince1970)])
        try database.run("UPDATE chats SET updated = ? WHERE id = ?", [.double(Date().timeIntervalSince1970), .text(chatID)])
    }

    /// Removes a message and everything after it, e.g. to regenerate or edit a prompt.
    public func truncate(chatID: String, from messageID: UUID) throws {
        try database.run("""
        DELETE FROM messages WHERE chat_id = ?1 AND idx >= (SELECT idx FROM messages WHERE id = ?2 AND chat_id = ?1)
        """, [.text(chatID), .text(messageID.uuidString)])
    }

    /// Makes the stored transcript match `messages`: keeps the shared prefix, drops the rest, appends the new tail.
    /// Regenerating or editing a prompt rewrites only what changed.
    public func sync(_ messages: [ChatMessage], to chatID: String) throws {
        let stored = try database.query("SELECT id FROM messages WHERE chat_id = ? ORDER BY idx",
                                        values: [.text(chatID)]) { $0.text(0) }
        var common = 0
        while common < stored.count, common < messages.count, stored[common] == messages[common].id.uuidString { common += 1 }
        if common < stored.count, let first = UUID(uuidString: stored[common]) {
            try truncate(chatID: chatID, from: first)
        }
        for message in messages[common...] { try append(message, to: chatID) }
    }

    public func rename(_ chatID: String, to title: String) throws {
        try database.run("UPDATE chats SET title = ? WHERE id = ?", [.text(title), .text(chatID)])
    }

    public func setModel(_ model: AIModelRef?, for chatID: String) throws {
        try database.run("UPDATE chats SET model = ? WHERE id = ?", [model.map { .text($0.storageKey) } ?? .null, .text(chatID)])
    }

    public func delete(_ chatID: String) throws {
        try database.run("DELETE FROM chats WHERE id = ?", [.text(chatID)])
    }

    public func deleteAll() throws {
        try database.execute("DELETE FROM messages; DELETE FROM chats;")
    }
}
