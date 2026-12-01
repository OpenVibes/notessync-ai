import Foundation
import SQLite3

/// Thin wrapper over the system SQLite. Not thread safe: `LocalStore` serializes access.
final class SQLiteDB {
    struct SQLiteError: Error, CustomStringConvertible {
        var code: Int32
        var message: String
        var description: String { "SQLite error \(code): \(message)" }
    }

    private(set) var handle: OpaquePointer?

    init(path: String) throws {
        var h: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &h, flags, nil)
        guard rc == SQLITE_OK, let h else {
            let msg = h.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            if let h { sqlite3_close(h) }
            throw SQLiteError(code: rc, message: msg)
        }
        handle = h
        sqlite3_busy_timeout(h, 5000)
    }

    deinit {
        if let handle { sqlite3_close_v2(handle) }
    }

    func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            throw SQLiteError(code: rc, message: msg)
        }
    }

    func prepare(_ sql: String) throws -> Statement {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw SQLiteError(code: rc, message: String(cString: sqlite3_errmsg(handle)) + " in: " + sql)
        }
        return Statement(stmt, db: self)
    }

    /// Runs `sql` with `binds`, discarding rows.
    func run(_ sql: String, _ binds: [SQLValue] = []) throws {
        let st = try prepare(sql)
        st.bind(binds)
        while try st.step() {}
    }

    /// Runs `sql` and maps every row.
    func query<T>(_ sql: String, _ binds: [SQLValue] = [], _ map: (Statement) -> T) throws -> [T] {
        let st = try prepare(sql)
        st.bind(binds)
        var rows: [T] = []
        while try st.step() { rows.append(map(st)) }
        return rows
    }

    func scalarInt(_ sql: String, _ binds: [SQLValue] = []) throws -> Int {
        try query(sql, binds) { Int($0.int(0)) }.first ?? 0
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do {
            let v = try body()
            try exec("COMMIT")
            return v
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    var changes: Int { Int(sqlite3_changes(handle)) }
}

enum SQLValue {
    case null
    case int(Int64)
    case double(Double)
    case text(String)

    static func opt(_ s: String?) -> SQLValue { s.map { .text($0) } ?? .null }
    static func opt(_ t: Timestamp?) -> SQLValue { t.map { .int($0.millis) } ?? .null }
    static func bool(_ b: Bool) -> SQLValue { .int(b ? 1 : 0) }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class Statement {
    private let stmt: OpaquePointer
    private unowned let db: SQLiteDB

    init(_ stmt: OpaquePointer, db: SQLiteDB) {
        self.stmt = stmt
        self.db = db
    }

    deinit { sqlite3_finalize(stmt) }

    func bind(_ values: [SQLValue]) {
        for (i, v) in values.enumerated() {
            let idx = Int32(i + 1)
            switch v {
            case .null: sqlite3_bind_null(stmt, idx)
            case .int(let n): sqlite3_bind_int64(stmt, idx, n)
            case .double(let d): sqlite3_bind_double(stmt, idx, d)
            case .text(let s): sqlite3_bind_text(stmt, idx, s, -1, SQLITE_TRANSIENT)
            }
        }
    }

    /// True while a row is available.
    func step() throws -> Bool {
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW { return true }
        if rc == SQLITE_DONE { return false }
        throw SQLiteDB.SQLiteError(code: rc, message: String(cString: sqlite3_errmsg(db.handle)))
    }

    func int(_ col: Int32) -> Int64 { sqlite3_column_int64(stmt, col) }
    func double(_ col: Int32) -> Double { sqlite3_column_double(stmt, col) }
    func isNull(_ col: Int32) -> Bool { sqlite3_column_type(stmt, col) == SQLITE_NULL }

    func text(_ col: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, col) else { return "" }
        return String(cString: c)
    }

    func optText(_ col: Int32) -> String? { isNull(col) ? nil : text(col) }
    func optTimestamp(_ col: Int32) -> Timestamp? { isNull(col) ? nil : Timestamp(millis: int(col)) }
}
