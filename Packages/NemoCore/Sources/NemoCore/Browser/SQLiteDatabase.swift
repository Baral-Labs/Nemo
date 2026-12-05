import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A value bound to a statement parameter.
package enum SQLiteValue {
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)
    case null
}

/// Minimal SQLite access for browser databases and Nemo's own stores.
package final class SQLiteDatabase {
    package struct Failure: Error, CustomStringConvertible {
        package let description: String
        /// SQLite's primary result code (`SQLITE_BUSY`, `SQLITE_CORRUPT`, …), or `SQLITE_ERROR` when unknown.
        package let code: Int32

        package init(description: String, code: Int32 = SQLITE_ERROR) {
            self.description = description
            self.code = code
        }

        /// The file itself is damaged or isn't a database, as opposed to a temporary problem (busy, full disk, permissions).
        package var isCorruption: Bool { code == SQLITE_CORRUPT || code == SQLITE_NOTADB }
    }

    private func failure() -> Failure {
        Failure(description: String(cString: sqlite3_errmsg(handle)), code: sqlite3_errcode(handle) & 0xff)
    }

    package struct Row {
        fileprivate let statement: OpaquePointer

        package func text(_ column: Int32) -> String? {
            guard let raw = sqlite3_column_text(statement, column) else { return nil }
            return String(cString: raw)
        }

        package func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }

        package func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }

        package func blob(_ column: Int32) -> Data? {
            let count = Int(sqlite3_column_bytes(statement, column))
            guard count > 0, let raw = sqlite3_column_blob(statement, column) else { return nil }
            return Data(bytes: raw, count: count)
        }

        package func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
    }

    private var handle: OpaquePointer?

    package init(path: String, writable: Bool = false, create: Bool = false) throws {
        let flags = (writable ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY) | (create ? SQLITE_OPEN_CREATE : 0) | SQLITE_OPEN_NOMUTEX
        let result = sqlite3_open_v2(path, &handle, flags, nil)
        guard result == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(handle)
            handle = nil
            throw Failure(description: message, code: result & 0xff)
        }
        sqlite3_busy_timeout(handle, 200)
    }

    deinit { sqlite3_close(handle) }

    package func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw failure()
        }
    }

    package func query<T>(_ sql: String, bind: [Int64] = [], _ transform: (Row) -> T?) throws -> [T] {
        try query(sql, values: bind.map { .int($0) }, transform)
    }

    package func query<T>(_ sql: String, values: [SQLiteValue], _ transform: (Row) -> T?) throws -> [T] {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        var rows: [T] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw failure() }
            if let row = transform(Row(statement: statement)) { rows.append(row) }
        }
        return rows
    }

    /// Runs a statement that returns no rows; returns the last inserted row ID.
    @discardableResult
    package func run(_ sql: String, _ values: [SQLiteValue] = []) throws -> Int64 {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw failure()
        }
        return sqlite3_last_insert_rowid(handle)
    }

    private func prepare(_ sql: String, _ values: [SQLiteValue]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw failure()
        }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .int(let int): sqlite3_bind_int64(statement, index, int)
            case .double(let double): sqlite3_bind_double(statement, index, double)
            case .text(let text): sqlite3_bind_text(statement, index, text, -1, SQLITE_TRANSIENT)
            case .blob(let data):
                _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32(data.count), SQLITE_TRANSIENT) }
            case .null: sqlite3_bind_null(statement, index)
            }
        }
        return statement
    }

    /// Opens a private copy of the database at `path` (with its WAL/journal), since browsers keep theirs locked.
    package static func withSnapshot<T>(of path: String, fileManager: FileManager = .default, _ body: (SQLiteDatabase) throws -> T) throws -> T {
        let directory = fileManager.temporaryDirectory.appending(path: "nemo-browser-\(UUID().uuidString)")
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: directory) }
        let source = URL(filePath: path)
        let copy = directory.appending(path: source.lastPathComponent)
        try fileManager.copyItem(at: source, to: copy)
        for suffix in ["-wal", "-shm", "-journal"] {
            let sidecar = path + suffix
            if fileManager.fileExists(atPath: sidecar) {
                try? fileManager.copyItem(atPath: sidecar, toPath: copy.path(percentEncoded: false) + suffix)
            }
        }
        // Writable so SQLite can recover the copied WAL; the copy is discarded afterwards.
        let database = try SQLiteDatabase(path: copy.path(percentEncoded: false), writable: true)
        return try body(database)
    }
}
