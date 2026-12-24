import Foundation
import SQLite3

public struct SQLiteError: Error, CustomStringConvertible {
    public var code: Int32
    public var message: String
    public var description: String { "SQLite error \(code): \(message)" }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Minimal, dependency-free SQLite wrapper. Not thread-safe by itself; `UsageStore` serialises access.
public final class SQLiteDatabase {
    let handle: OpaquePointer
    public let path: String

    public init(path: String) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK, let db else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let db { sqlite3_close(db) }
            throw SQLiteError(code: rc, message: msg)
        }
        handle = db
        self.path = path
        sqlite3_busy_timeout(db, 3000)
        if path != ":memory:" {
            try execute("PRAGMA journal_mode = WAL")
        }
        try execute("PRAGMA synchronous = NORMAL")
        try execute("PRAGMA foreign_keys = ON")
        // NETORA's queries touch a few hundred rows at most; a 512 KB page cache (default is 2 MB) is plenty.
        try execute("PRAGMA cache_size = -512")
    }

    /// Frees SQLite's page cache and other unused memory held by this connection.
    public func releaseMemory() { sqlite3_db_release_memory(handle) }

    deinit { sqlite3_close_v2(handle) }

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

    /// Runs `body` inside a transaction; rolls back on error.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    public var userVersion: Int {
        let value: Int?? = try? prepare("PRAGMA user_version").first { Int($0.int(0)) }
        return (value ?? nil) ?? 0
    }

    public func setUserVersion(_ v: Int) throws { try execute("PRAGMA user_version = \(v)") }

    public func integrityOK() -> Bool {
        (try? prepare("PRAGMA quick_check").first { $0.string(0) }) == "ok"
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

    @discardableResult
    public func bind(_ values: [SQLBindable]) -> Statement {
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        for (i, v) in values.enumerated() {
            let idx = Int32(i + 1)
            switch v.sqlValue {
            case .int(let x): sqlite3_bind_int64(stmt, idx, x)
            case .double(let x): sqlite3_bind_double(stmt, idx, x)
            case .text(let s): sqlite3_bind_text(stmt, idx, s, -1, SQLITE_TRANSIENT)
            case .null: sqlite3_bind_null(stmt, idx)
            }
        }
        return self
    }

    public func run(_ values: SQLBindable...) throws {
        bind(values)
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw SQLiteError(code: rc, message: db.errorMessage) }
        sqlite3_reset(stmt)
    }

    public func query(_ values: [SQLBindable] = [], _ row: (Row) throws -> Void) throws {
        bind(values)
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW { try row(Row(stmt: stmt)) }
            else if rc == SQLITE_DONE { break }
            else { throw SQLiteError(code: rc, message: db.errorMessage) }
        }
        sqlite3_reset(stmt)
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
