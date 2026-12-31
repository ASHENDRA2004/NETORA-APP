import Foundation
import SQLite3

public struct SQLiteError: Error, CustomStringConvertible {
    public var code: Int32
    public var message: String
    public init(code: Int32, message: String) {
        self.code = code
        self.message = message
    }
    /// Technical detail for logs. User-facing text comes from `UsageStoreError`, never from this.
    public var description: String { "SQLite error \(code): \(message)" }
    /// SQLite's own verdict that the file is damaged or is not a database at all.
    public var meansCorruptFile: Bool {
        let primary = code & 0xFF
        return primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB
    }
}

/// Result of `PRAGMA quick_check` that actually ran to completion.
public enum IntegrityResult: Equatable, Sendable {
    case ok
    /// SQLite examined the file and reported these problems.
    case corrupt([String])
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Minimal, dependency-free SQLite wrapper. Not thread-safe by itself; `UsageStore` serialises access.
public final class SQLiteDatabase {
    let handle: OpaquePointer
    public let path: String
    private var isClosed = false

    /// Opens (creating if needed) a read-write connection. With `readOnly`, opens an existing file without
    /// changing it: no journal-mode switch and, on close, no checkpoint of the WAL.
    public init(path: String, readOnly: Bool = false) throws {
        var db: OpaquePointer?
        let flags = (readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE)) | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK, let db else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let db { sqlite3_close(db) }
            throw SQLiteError(code: rc, message: msg)
        }
        handle = db
        self.path = path
        sqlite3_busy_timeout(db, 3000)
        do {
            if !readOnly {
                if path != ":memory:" {
                    try execute("PRAGMA journal_mode = WAL")
                }
                try execute("PRAGMA synchronous = NORMAL")
                try execute("PRAGMA foreign_keys = ON")
                // Overwrite deleted content with zeros, so "Delete everything" and "Forget network name" really
                // remove the old data from the file instead of leaving it in free pages.
                try execute("PRAGMA secure_delete = ON")
            }
            // NETORA's queries touch a few hundred rows at most; a 512 KB page cache (default is 2 MB) is plenty.
            try execute("PRAGMA cache_size = -512")
        } catch {
            // Close the half-configured connection here; `isClosed` stops `deinit` from closing it a second time.
            sqlite3_close_v2(db)
            isClosed = true
            throw error
        }
    }

    /// Frees SQLite's page cache and other unused memory held by this connection.
    public func releaseMemory() { sqlite3_db_release_memory(handle) }

    /// Closes the connection now. Fails (and leaves the connection open) if statements are still alive.
    public func close() throws {
        guard !isClosed else { return }
        let rc = sqlite3_close(handle)
        guard rc == SQLITE_OK else { throw SQLiteError(code: rc, message: errorMessage) }
        isClosed = true
    }

    deinit {
        if !isClosed { sqlite3_close_v2(handle) }
    }

    public var errorMessage: String { String(cString: sqlite3_errmsg(handle)) }

    public func execute(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? errorMessage
            sqlite3_free(err)
            throw SQLiteError(code: rc, message: msg)
        }
    }

    public func prepare(_ sql: String) throws -> Statement {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else { throw SQLiteError(code: rc, message: errorMessage + " in: " + sql) }
        return Statement(stmt, db: self)
    }

    /// Whether a transaction is currently open on this connection.
    public var isInTransaction: Bool { sqlite3_get_autocommit(handle) == 0 }

    /// Runs `body` inside a transaction; rolls back on error.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try execute("COMMIT")
            return value
        } catch {
            // SQLite rolls back by itself after some errors. Only a transaction that is still open needs ROLLBACK,
            // and if that fails the connection is in an unknown state, which matters more than the first error.
            if isInTransaction {
                try execute("ROLLBACK")
            }
            throw error
        }
    }

    public func userVersion() throws -> Int {
        guard let v = try prepare("PRAGMA user_version").first([], { Int($0.int(0)) }) else {
            throw SQLiteError(code: SQLITE_ERROR, message: "PRAGMA user_version returned no row")
        }
        return v
    }

    public func setUserVersion(_ v: Int) throws { try execute("PRAGMA user_version = \(v)") }

    /// Runs `PRAGMA quick_check`. Throws if the check itself could not run (busy, I/O error, …), unless SQLite's
    /// error says the file is damaged or not a database, which is reported as `.corrupt`.
    public func quickCheck() throws -> IntegrityResult {
        let rows: [String]
        do {
            rows = try prepare("PRAGMA quick_check").map { $0.string(0) }
        } catch let e as SQLiteError where e.meansCorruptFile {
            return .corrupt([e.message])
        }
        if rows == ["ok"] { return .ok }
        if rows.isEmpty { throw SQLiteError(code: SQLITE_ERROR, message: "PRAGMA quick_check returned no rows") }
        return .corrupt(rows)
    }
}

public enum SQLValue {
    case int(Int64)
    case double(Double)
    case text(String)
    case null
}

public protocol SQLBindable { var sqlValue: SQLValue { get } }
extension Int: SQLBindable { public var sqlValue: SQLValue { .int(Int64(self)) } }
extension Int64: SQLBindable { public var sqlValue: SQLValue { .int(self) } }
extension Int32: SQLBindable { public var sqlValue: SQLValue { .int(Int64(self)) } }
extension UInt32: SQLBindable { public var sqlValue: SQLValue { .int(Int64(self)) } }
/// Stored as signed 64-bit; byte counters never approach 2^63 in practice.
extension UInt64: SQLBindable { public var sqlValue: SQLValue { .int(Int64(bitPattern: self)) } }
extension Double: SQLBindable { public var sqlValue: SQLValue { .double(self) } }
extension String: SQLBindable { public var sqlValue: SQLValue { .text(self) } }
extension Bool: SQLBindable { public var sqlValue: SQLValue { .int(self ? 1 : 0) } }
extension Date: SQLBindable { public var sqlValue: SQLValue { .double(timeIntervalSince1970) } }
extension Optional: SQLBindable where Wrapped: SQLBindable {
    public var sqlValue: SQLValue { self?.sqlValue ?? .null }
}

public final class Statement {
    let stmt: OpaquePointer
    unowned let db: SQLiteDatabase

    init(_ stmt: OpaquePointer, db: SQLiteDatabase) {
        self.stmt = stmt
        self.db = db
    }

    deinit { sqlite3_finalize(stmt) }

    /// Number of `?` placeholders in the statement.
    public var parameterCount: Int { Int(sqlite3_bind_parameter_count(stmt)) }

    /// Binds `values` to the placeholders, in order. The count must match exactly, and every bind must succeed.
    public func bind(_ values: [SQLBindable]) throws {
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        guard values.count == parameterCount else {
            throw SQLiteError(code: SQLITE_RANGE,
                              message: "statement has \(parameterCount) placeholder(s) but \(values.count) value(s) were given")
        }
        for (i, v) in values.enumerated() {
            let idx = Int32(i + 1)
            let rc: Int32
            switch v.sqlValue {
            case .int(let x): rc = sqlite3_bind_int64(stmt, idx, x)
            case .double(let x): rc = sqlite3_bind_double(stmt, idx, x)
            case .text(let s): rc = sqlite3_bind_text(stmt, idx, s, -1, SQLITE_TRANSIENT)
            case .null: rc = sqlite3_bind_null(stmt, idx)
            }
            guard rc == SQLITE_OK else {
                let message = db.errorMessage
                sqlite3_clear_bindings(stmt)
                throw SQLiteError(code: rc, message: "binding value \(idx): " + message)
            }
        }
    }

    public func run(_ values: SQLBindable...) throws {
        // Reset on every exit path so a failed step never leaves the statement holding a read or write lock.
        defer { sqlite3_reset(stmt) }
        try bind(values)
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw SQLiteError(code: rc, message: db.errorMessage) }
    }

    public func query(_ values: [SQLBindable] = [], _ row: (Row) throws -> Void) throws {
        defer { sqlite3_reset(stmt) }
        try bind(values)
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW { try row(Row(stmt: stmt)) }
            else if rc == SQLITE_DONE { break }
            else { throw SQLiteError(code: rc, message: db.errorMessage) }
        }
    }

    public func map<T>(_ values: [SQLBindable] = [], _ transform: (Row) throws -> T) throws -> [T] {
        var out: [T] = []
        try query(values) { out.append(try transform($0)) }
        return out
    }

    public func first<T>(_ values: [SQLBindable] = [], _ transform: (Row) throws -> T) throws -> T? {
        try map(values, transform).first
    }
}

public struct Row {
    let stmt: OpaquePointer
    public func int(_ i: Int32) -> Int64 { sqlite3_column_int64(stmt, i) }
    public func uint(_ i: Int32) -> UInt64 { UInt64(bitPattern: max(0, sqlite3_column_int64(stmt, i))) }
    public func double(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
    public func isNull(_ i: Int32) -> Bool { sqlite3_column_type(stmt, i) == SQLITE_NULL }
    public func string(_ i: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, i) else { return "" }
        return String(cString: c)
    }
    public func optString(_ i: Int32) -> String? { isNull(i) ? nil : string(i) }
    public func date(_ i: Int32) -> Date { Date(timeIntervalSince1970: double(i)) }
}
