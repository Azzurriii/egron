import Foundation
import SQLite3

/// `SQLITE_TRANSIENT`: tells SQLite to copy bound text/blob immediately (the C macro is not importable).
private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public struct SQLiteError: Error, CustomStringConvertible, Sendable {
    public let code: Int32
    public let message: String
    public let sql: String
    public var description: String { "SQLite error \(code): \(message) [\(sql)]" }
}

/// A value bound to a `?` placeholder. Every statement in Egron binds values; SQL strings are constants.
enum SQLValue {
    case int(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
    case null

    static func int(_ v: Int) -> SQLValue { .int(Int64(v)) }
    static func date(_ d: Date) -> SQLValue { .real(d.timeIntervalSince1970) }
    static func optionalText(_ s: String?) -> SQLValue { s.map(SQLValue.text) ?? .null }
    static func bool(_ b: Bool) -> SQLValue { .int(b ? 1 : 0) }
}

/// A result row, valid only inside the `query` callback.
struct SQLRow {
    fileprivate let stmt: OpaquePointer
    func int(_ i: Int32) -> Int64 { sqlite3_column_int64(stmt, i) }
    func double(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
    func text(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
    func optionalText(_ i: Int32) -> String? { sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : text(i) }
    func date(_ i: Int32) -> Date { Date(timeIntervalSince1970: double(i)) }
    func data(_ i: Int32) -> Data {
        guard let p = sqlite3_column_blob(stmt, i) else { return Data() }
        return Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, i)))
    }
}

/// Thin wrapper over one SQLite connection. Not thread-safe: owned by `Store`.
final class SQLiteDatabase {
    private var handle: OpaquePointer?

    init(path: String, readOnly: Bool = false) throws {
        var db: OpaquePointer?
        let access = readOnly ? SQLITE_OPEN_READONLY | SQLITE_OPEN_URI : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let flags = access | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK, let db else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open database"
            if let db { sqlite3_close_v2(db) }
            throw SQLiteError(code: rc, message: msg, sql: "open \(path)")
        }
        handle = db
        sqlite3_busy_timeout(db, 3000)
    }

    deinit { if let handle { sqlite3_close_v2(handle) } }

    func execute(_ sql: StaticString) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql.description, nil, nil, &err)
        if rc != SQLITE_OK {
            let message = err.map { String(cString: $0) } ?? "unknown error"
            sqlite3_free(err)
            throw SQLiteError(code: rc, message: message, sql: sql.description)
        }
    }

    @discardableResult
    func run(_ sql: StaticString, _ params: [SQLValue] = []) throws -> Int {
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw error(rc, sql) }
        return Int(sqlite3_changes(handle))
    }

    /// Prepare once per batch. Statements and bindings never live beyond this call.
    func runMany<T>(_ sql: StaticString, _ rows: [T], _ parameters: (T) throws -> [SQLValue]) throws {
        guard !rows.isEmpty else { return }
        let stmt = try prepare(sql, [])
        defer { sqlite3_finalize(stmt) }
        for row in rows {
            try bind(try parameters(row), to: stmt, sql: sql)
            let rc = sqlite3_step(stmt)
            guard rc == SQLITE_DONE else { throw error(rc, sql) }
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
    }

    func query<T>(_ sql: StaticString, _ params: [SQLValue] = [], _ map: (SQLRow) throws -> T) throws -> [T] {
        try compactQuery(sql, params) { try map($0) }
    }

    func compactQuery<T>(_ sql: StaticString, _ params: [SQLValue], _ map: (SQLRow) throws -> T?) throws -> [T] {
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        var out: [T] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                if let value = try map(SQLRow(stmt: stmt)) { out.append(value) }
            } else if rc == SQLITE_DONE { break }
            else { throw error(rc, sql) }
        }
        return out
    }

    func transaction<T>(beforeCommit: (@MainActor @Sendable () throws -> Void)? = nil,
                        afterCommit: (@MainActor @Sendable () -> Void)? = nil,
                        _ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let v = try body()
            if beforeCommit != nil || afterCommit != nil {
                // The Store stays isolated throughout. No other statement can run on
                // this connection between the final policy check and COMMIT.
                func finish() throws {
                    try MainActor.assumeIsolated { try beforeCommit?() }
                    try execute("COMMIT")
                    MainActor.assumeIsolated { afterCommit?() }
                }
                if Thread.isMainThread { try finish() }
                else { try DispatchQueue.main.sync(execute: finish) }
            } else {
                try execute("COMMIT")
            }
            return v
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    var userVersion: Int {
        get throws { Int(try query("PRAGMA user_version", []) { $0.int(0) }.first ?? 0) }
    }

    func setUserVersion(_ v: Int) throws {
        // PRAGMA cannot take bound parameters; the value is an Int we format ourselves.
        var err: UnsafeMutablePointer<CChar>?
        let sql = "PRAGMA user_version = \(Int(v))"
        if sqlite3_exec(handle, sql, nil, nil, &err) != SQLITE_OK {
            let m = err.map { String(cString: $0) } ?? "unknown"; sqlite3_free(err)
            throw SQLiteError(code: SQLITE_ERROR, message: m, sql: sql)
        }
    }

    private func prepare(_ sql: StaticString, _ params: [SQLValue]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql.description, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else { throw error(rc, sql) }
        do { try bind(params, to: stmt, sql: sql) }
        catch { sqlite3_finalize(stmt); throw error }
        return stmt
    }

    private func bind(_ params: [SQLValue], to stmt: OpaquePointer, sql: StaticString) throws {
        for (i, p) in params.enumerated() {
            let idx = Int32(i + 1)
            let brc: Int32
            switch p {
            case .int(let v): brc = sqlite3_bind_int64(stmt, idx, v)
            case .real(let v): brc = sqlite3_bind_double(stmt, idx, v)
            case .text(let v): brc = sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            case .blob(let v):
                brc = v.withUnsafeBytes { sqlite3_bind_blob(stmt, idx, $0.baseAddress, Int32($0.count), SQLITE_TRANSIENT_DESTRUCTOR) }
            case .null: brc = sqlite3_bind_null(stmt, idx)
            }
            guard brc == SQLITE_OK else { throw error(brc, sql) }
        }
    }

    private func error(_ code: Int32, _ sql: StaticString) -> SQLiteError {
        SQLiteError(code: code, message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "closed", sql: sql.description)
    }
}
