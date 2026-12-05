import Foundation
import SQLite3
import OSLog

extension SQLiteDatabase {
    /// Runs `body` in an immediate transaction (a write lock up front, so read-modify-write sequences can't interleave
    /// with another connection), rolling back if it throws.
    package func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}

/// Opens one of Nemo's own SQLite stores, setting up the schema and replacing a damaged file instead of failing.
package enum StoreDatabase {
    private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Storage")

    /// Opens (creating when missing) `url` and runs `schema`. Only when the file is damaged (fails the integrity check,
    /// or SQLite says it is corrupt or not a database) is it moved aside as `<name>.corrupt-<timestamp>` (with its WAL
    /// files) and a fresh one created. Anything else (busy, full disk, permissions) is thrown, leaving the file alone.
    package static func open(at url: URL, schema: String, fileManager: FileManager = .default) throws -> SQLiteDatabase {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            return try attempt(url, schema: schema)
        } catch let error as SQLiteDatabase.Failure where error.isCorruption {
            guard fileManager.fileExists(atPath: url.path(percentEncoded: false)) else { throw error }
            logger.error("Store \(url.lastPathComponent, privacy: .public) is damaged (\(String(describing: error), privacy: .public)); starting fresh")
            try moveAside(url, fileManager: fileManager)
            return try attempt(url, schema: schema)
        }
    }

    private static func attempt(_ url: URL, schema: String) throws -> SQLiteDatabase {
        let database = try SQLiteDatabase(path: url.path(percentEncoded: false), writable: true, create: true)
        try database.execute("PRAGMA busy_timeout = 5000")
        let check = try database.query("PRAGMA quick_check(1)") { $0.text(0) }
        guard check.first == "ok" else {
            throw SQLiteDatabase.Failure(description: "integrity check failed: \(check.first ?? "no result")", code: SQLITE_CORRUPT)
        }
        try database.execute("PRAGMA journal_mode = WAL")
        try database.execute(schema)
        return database
    }

    /// Moves the damaged file aside. It is never deleted: if it can't be moved, opening fails instead.
    private static func moveAside(_ url: URL, fileManager: FileManager) throws {
        let stamp = String(Int(Date.now.timeIntervalSince1970))
        let base = url.path(percentEncoded: false)
        for suffix in ["", "-wal", "-shm"] {
            let source = URL(filePath: base + suffix)
            guard fileManager.fileExists(atPath: source.path(percentEncoded: false)) else { continue }
            let destination = URL(filePath: base + ".corrupt-\(stamp)" + suffix)
            try? fileManager.removeItem(at: destination)
            try fileManager.moveItem(at: source, to: destination)
        }
    }
}
